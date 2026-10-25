# scripts/controls/selection_controller.gd
# 选择与下令：左键点选 / 左键拖拽框选 / 点空地取消 / 右键移动（圆形预排布散开）。
#
# 【分组规则 —— 详见 ARCHITECTURE 第十四章】
#   selectable —— 所有可被选中的对象（英雄 / 兵 / 塔 / 基地）：**点选**查这个组
#   unit       —— 英雄、兵   ┐ 框选优先级：先收集 unit，非空即返回；
#   building   —— 塔、基地   ┘ unit 为空才收集 building
#   heroes     —— 英雄（怪物索敌用，本文件不碰）
#   不硬编码「英雄」：将来兵只要进 unit 组，自动就能被框选。
#
# 【本刀边界】不做 Shift 加选 / 双击选同类 / S 停止 / 物理挤开。
#   第三刀起：右键点敌方单位 = 指定攻击目标（下给选中单位的 attack_order）。
#   第十一刀起新增三样：
#     · A 键 = **攻击移动待命**（左键点地面下令 / 右键 / Esc 取消）—— 与放置模式同款：待命期间独占世界鼠标输入；
#     · Ctrl+数字 = 存编队、数字 = 调出编队（数据在 GameManager.formations，**英雄也能编队**）；
#     · 选中基地时右键点地面 = **设集结点**（基地本来就没有 move_to，原来这一支对它是空操作）。
#   ⚠️ Shift+数字（把编队加入当前选中）本刀**没做**：InputMap 的修饰键是精确匹配，
#      Shift 按下时普通 recall action 不会命中，要为它单独注册一组 action（留给下一刀）。
class_name SelectionController
extends Node2D

const GROUP_SELECTABLE := "selectable"
const GROUP_UNIT := "unit"
const GROUP_BUILDING := "building"
const GROUP_ENEMIES := "enemies"   # 右键点它 = 指定攻击目标（字符串与 enemy.gd 的 GROUP_ENEMIES 一致）

# 节点没有 pick_radius 属性时按这个半径处理。
# 显式保留是为了测试：自检会拿一个裸 Node2D 当「假建筑」验框选优先级。
const DEFAULT_PICK_RADIUS := 24.0

# 圆形预排布的最小间距（像素）。保证落点不重叠。
const MIN_SPACING := 48.0

# 拖拽超过这么多像素才算框选，否则算单击
const DRAG_THRESHOLD := 6.0

# ---------- 快捷键（第十一刀，运行时注册 InputMap action）----------
# 不写 project.godot 的 [input] 段（ARCHITECTURE 第十四章：运行时注册一律先 has_action 判重）。
const ACTION_ATTACK_MOVE := "attack_move"
# 编队槽位 action：**只绑数字键**，Ctrl 与否在 _handle_shortcut 里自己判 ——
# 不拆成 save / recall 两组，原因见 _handle_shortcut 的注释（InputMap 非精确匹配不比修饰键）。
const ACTION_FORMATION_SLOT := "formation_slot_"      # 后缀 = 槽位号 1..9
const FORMATION_SLOTS := 9

# 技能槽（第十四刀批 2A：3 槽固定 → 12 槽动态）：action 后缀 = **槽位索引 0..11**。
# 【键位表可改】默认 QWERASDFZXCV；`rebind_skill_slot(i, keycode)` 换键（不持久化，存档后续做）。
# 【被动光环不在这里】它是技能栏右侧独立的一格，不响应按键 —— 所以没有它的 action。
const ACTION_SKILL_SLOT := "skill_slot_"
const SKILL_SLOTS := SkillData.SLOT_COUNT
const DEFAULT_SKILL_KEYS := [KEY_Q, KEY_W, KEY_E, KEY_R, KEY_A, KEY_S, KEY_D, KEY_F, KEY_Z, KEY_X, KEY_C, KEY_V]
var _skill_keys: Array = DEFAULT_SKILL_KEYS.duplicate()
const KEY_ATTACK_MOVE := KEY_A

@export var selection_box_path: NodePath   # 指向 SelectionBox（可留空）

var selected: Array = []

# 本次左键按下是否真的落到世界里。
# 控件在自己处理点击的过程中被移除 / 销毁时，Viewport 会丢掉「这次点击已被 GUI 处理」的标记，
# 抬起事件就漏进了 _unhandled_input —— 若拿上一次残留的 _drag_start_world 去算，就会凭空
# 触发一次框选 / 取消选中。所以抬起必须**有配对的按下**才处理。
var _press_seen := false

var _dragging := false
var _drag_start_world := Vector2.ZERO
var _box: Node2D = null

# 攻击移动待命（A 键）：进入后**独占**世界鼠标输入 —— 左键下令、右键 / Esc 取消，全部吞掉事件。
# 【为什么不是"按住 A + 左键"】按住式与 Godot 的 action 语义冲突，也不好模拟测试；
#   放置模式已经证明"待命态 + 吞事件"这套可行（见 T13 的那几项断言）。
var attack_move_armed := false

# ---------- 技能瞄准待命（第十四刀批 2A）----------
# 与放置模式 / 攻击移动**同一套结构**：进入后独占世界鼠标输入，左键确认、右键或 Esc 取消，全部吞掉事件。
# 三种模式由技能数据决定（SkillData.TargetMode 的 UNIT / POINT / DIRECTION）。
enum AimMode { NONE, UNIT, POINT, DIRECTION }

var aim_mode: int = AimMode.NONE
var aim_slot: int = -1
var aim_caster = null            # 用哪个选中单位的技能（进入待命时定下；多选时取第一个会这个技能的）

# 进入瞄准待命。成功返回 true（找不到会这个技能的单位就返回 false，不进入）。
# 【互斥】进入瞄准会取消攻击移动待命，反之亦然 —— 两个待命态同时开着必然有一个收不到输入。
func arm_skill_aim(slot: int) -> bool:
	var caster = null
	var sk: SkillData = null
	for u in selected:
		if u == null or not is_instance_valid(u) or not u.has_method("skill_book"):
			continue
		var book = u.skill_book()
		if book == null:
			continue
		var s: SkillData = book.skill_in_slot(slot)
		if s != null and s.target_mode != SkillData.TargetMode.SELF:
			caster = u
			sk = s
			break
	if caster == null or sk == null:
		return false
	cancel_attack_move()
	aim_caster = caster
	aim_slot = slot
	match sk.target_mode:
		SkillData.TargetMode.UNIT:
			aim_mode = AimMode.UNIT
		SkillData.TargetMode.POINT:
			aim_mode = AimMode.POINT
		SkillData.TargetMode.DIRECTION:
			aim_mode = AimMode.DIRECTION
		_:
			aim_mode = AimMode.NONE
	return aim_mode != AimMode.NONE

func cancel_skill_aim() -> void:
	aim_mode = AimMode.NONE
	aim_slot = -1
	aim_caster = null

# 确认瞄准（左键）。world_point 是**世界坐标**（调用方用 _event_world_pos 取）。
# **点非法目标不取消待命**（与放置模式「非法位置不落子」同款）：返回 ok=false 并保持待命，让玩家重新点。
func confirm_skill_aim(world_point: Vector2) -> Dictionary:
	if aim_mode == AimMode.NONE:
		return {"ok": false, "reason": "not_aiming"}
	if aim_caster == null or not is_instance_valid(aim_caster):
		cancel_skill_aim()
		return {"ok": false, "reason": "no_caster"}
	var target = null
	if aim_mode == AimMode.UNIT:
		# 两段拾取：先按**可选组**（英雄 / 兵 / 塔 / 基地），再按**敌方组** ——
		# ⚠️ 怪**不在 selectable 里**（enemy.gd 只进 enemies / units_all），只查 _topmost_at 永远点不到敌人。
		target = _topmost_at(world_point)
		if target == null or not TargetQuery.is_unit(target):
			target = enemy_at_world_point(world_point)
		if target == null or not is_instance_valid(target) or not TargetQuery.is_unit(target):
			return {"ok": false, "reason": "bad_target"}     # 保持待命
	var fired := 0
	var last_reason := ""
	var results: Array = []
	for u in selected:
		if u == null or not is_instance_valid(u) or not u.has_method("cast_skill_slot") or not u.has_method("skill_book"):
			continue
		var book = u.skill_book()
		var sk: SkillData = null if book == null else book.skill_in_slot(aim_slot)
		if sk == null or sk.target_mode == SkillData.TargetMode.SELF:
			continue
		var aim: Dictionary = {"target": target, "point": world_point}
		if sk.target_mode == SkillData.TargetMode.DIRECTION:
			var origin: Vector2 = (u as Node2D).global_position
			var d: Vector2 = world_point - origin
			aim["direction"] = d.normalized() if d.length() > 0.01 else Vector2.RIGHT
		var r: Dictionary = u.cast_skill_slot(aim_slot, aim)
		results.append(r)
		if bool(r.get("ok", false)):
			fired += 1
		else:
			last_reason = String(r.get("reason", ""))
	if fired > 0:
		cancel_skill_aim()
		# results = 每个单位的释放详情（行为实例节点在 actions[i].node）—— 自检与调试都看它
		return {"ok": true, "fired": fired, "point": world_point, "target": target, "slot": aim_slot, "results": results}
	# 一个都没放出去：目标不合法（no_target）时保持待命，其它原因（冷却 / 未学习）也保持待命
	return {"ok": false, "reason": last_reason if last_reason != "" else "not_castable"}

func _ready() -> void:
	if selection_box_path != NodePath():
		_box = get_node_or_null(selection_box_path)
	_setup_actions()

# 运行时注册快捷键。数字键用 physical_keycode（物理位置稳定，不受键盘布局影响）。
func _setup_actions() -> void:
	_ensure_key_action(ACTION_ATTACK_MOVE, KEY_ATTACK_MOVE)
	for n in range(1, FORMATION_SLOTS + 1):
		_ensure_key_action(ACTION_FORMATION_SLOT + str(n), KEY_1 + (n - 1))
	# 12 个技能槽：action 后缀 = 槽位索引 0..11（用 physical_keycode：物理位置稳定，不受键盘布局影响）
	for i in range(SKILL_SLOTS):
		_ensure_key_action(ACTION_SKILL_SLOT + str(i), int(_skill_keys[i]))

# 技能槽当前绑的键（技能栏用它显示键位标签；单一来源 = InputMap，所以重绑后标签自动跟着变）
func skill_key(index: int) -> int:
	if index < 0 or index >= SKILL_SLOTS:
		return 0
	return int(_skill_keys[index])

# 重绑某个技能槽（第十四刀批 2A）。**不持久化**（存档后续做）。
# 换键 = 先清空该 action 的所有 event 再绑新的 —— 只 add 不 erase 会出现「新旧两个键都能触发」。
func rebind_skill_slot(index: int, keycode: int) -> bool:
	if index < 0 or index >= SKILL_SLOTS or keycode == 0:
		return false
	_skill_keys[index] = keycode
	var action: String = ACTION_SKILL_SLOT + str(index)
	if InputMap.has_action(action):
		InputMap.action_erase_events(action)
	else:
		InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.physical_keycode = keycode
	InputMap.action_add_event(action, ev)
	return true

func _ensure_key_action(action: String, key: int) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.physical_keycode = key
	InputMap.action_add_event(action, ev)

# ---------- 世界坐标 API ----------
# 自检直接调这几个，不依赖真实鼠标；输入处理只是把屏幕坐标换算后转调它们。

func pick_radius_of(node) -> float:
	if node == null:
		return 0.0
	var v = node.get("pick_radius")
	if v == null:
		return DEFAULT_PICK_RADIUS
	return float(v)

# 单击：命中距离最近的那个（多个叠在一起时取最近的）
func select_at_world_point(p: Vector2) -> Array:
	var hit := _topmost_at(p)
	if hit == null:
		clear_selection()
		return []
	_set_selection([hit])
	return selected

# 框选：单位优先，单位为空才选建筑；两边都空 = 空数组 = 取消选择
func select_in_world_rect(rect: Rect2) -> Array:
	var units := _collect(GROUP_UNIT, rect)
	if not units.is_empty():
		_set_selection(units)
		return selected
	_set_selection(_collect(GROUP_BUILDING, rect))
	return selected

func clear_selection() -> void:
	_set_selection([])

# 右键下令：圆形预排布，每个选中单位各走各的落点
func issue_move_order(world_point: Vector2) -> void:
	var n := selected.size()
	if n == 0:
		return
	if n == 1:
		# 只有 1 个：直接走点击点
		_order_one(selected[0], world_point)
		return
	# 半径取「最小间距」与「圆周刚好放下 N 个单位」的较大者：
	# 圆周 2πR >= N × MIN_SPACING，所以相邻两点距离 >= MIN_SPACING，数学上保证不重叠。
	# 起始角固定 -90°（正上方），排布可复现、好断言。
	var radius := maxf(MIN_SPACING, float(n) * MIN_SPACING / TAU)
	for i in range(n):
		var ang := -PI * 0.5 + TAU * float(i) / float(n)
		_order_one(selected[i], world_point + Vector2.RIGHT.rotated(ang) * radius)

func _order_one(node, target: Vector2) -> void:
	if node != null and node.has_method("move_to"):
		node.move_to(target)

# 右键点敌方 → 把攻击目标下给所有选中单位（只有英雄实现了 attack_order）
func order_attack(target) -> void:
	for n in selected:
		if n != null and is_instance_valid(n) and n.has_method("attack_order"):
			n.attack_order(target)

# 世界坐标找敌方单位（命中半径用 pick_radius，没有就按默认 24）
func enemy_at_world_point(p: Vector2) -> Node:
	var best: Node = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(GROUP_ENEMIES):
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		var d: float = (n as Node2D).global_position.distance_to(p)
		if d <= pick_radius_of(n) and d < best_d:
			best_d = d
			best = n
	return best

# ---------- 攻击移动 / 编队 / 集结点（第十一刀）----------

# 进入攻击移动待命。**选中为空时不进入** —— 没东西可下令，进去只会让人以为坏了。
func arm_attack_move() -> bool:
	cancel_skill_aim()      # 两个待命态互斥（见 arm_skill_aim 注释）
	if selected.is_empty():
		return false
	attack_move_armed = true
	_set_cursor_cross(true)
	return true

func cancel_attack_move() -> void:
	if not attack_move_armed:
		return
	attack_move_armed = false
	_set_cursor_cross(false)

# 待命态改鼠标指针（视觉提示）。headless 没有 DisplayServer，跳过 —— 否则会刷无意义的报错。
func _set_cursor_cross(on: bool) -> void:
	if DisplayServer.get_name() == "headless":
		return
	Input.set_default_cursor_shape(Input.CURSOR_CROSS if on else Input.CURSOR_ARROW)

# 左键点地面 → 给所有选中单位下攻击移动令（只认实现了 attack_move_to 的单位：兵）。
# **下完令退出待命**（war3 同款：一次待命只下一次令；右键 / Esc 也能取消）。
func issue_attack_move(world_point: Vector2) -> void:
	for n in selected:
		if n != null and is_instance_valid(n) and n.has_method("attack_move_to"):
			n.attack_move_to(world_point)
	cancel_attack_move()

# 存编队：把当前选中快照进 GameManager.formations[slot]。
# 空选中 / 全是死单位 → 不存（存一个空编队会让「调出」看起来像坏了）。
func save_formation(slot: int) -> bool:
	if slot < 1 or slot > FORMATION_SLOTS:
		return false
	var alive: Array = []
	for n in selected:
		if n == null or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		alive.append(n)
	if alive.is_empty():
		return false
	GameManager.formations[slot] = alive
	return true

# 调出编队：**替换**当前选中。存的是节点引用，所以调出时必须过滤 ——
#   已死亡的英雄退出了 selectable、阵亡的兵已经被 queue_free，两者都不能再被选中。
func recall_formation(slot: int) -> Array:
	if slot < 1 or slot > FORMATION_SLOTS:
		return selected
	var saved: Array = GameManager.formations.get(slot, [])
	var alive: Array = []
	for n in saved:
		if n == null or not is_instance_valid(n):
			continue
		if not n.is_in_group(GROUP_SELECTABLE):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		alive.append(n)
	_set_selection(alive)
	return selected

# 选中的基地设集结点。用 has_method 而不是硬判 Base 类型 ——
# 将来的兵营只要实现同一个方法就自动能用（集结点是「生产建筑通用」的概念）。
func set_rally_point_if_base_selected(p: Vector2) -> bool:
	var hit := false
	for n in selected:
		if n != null and is_instance_valid(n) and n.has_method("set_rally_point"):
			n.set_rally_point(p)
			hit = true
	return hit

# ---------- 内部 ----------

func _topmost_at(p: Vector2) -> Node:
	var best: Node = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(GROUP_SELECTABLE):
		if not (n is Node2D):
			continue
		var d: float = (n as Node2D).global_position.distance_to(p)
		if d <= pick_radius_of(n) and d < best_d:
			best_d = d
			best = n
	return best

func _collect(group: String, rect: Rect2) -> Array:
	var out: Array = []
	for n in get_tree().get_nodes_in_group(group):
		if not (n is Node2D):
			continue
		# 圆-框相交的近似：把矩形外扩一个选取半径再判中心点
		if rect.grow(pick_radius_of(n)).has_point((n as Node2D).global_position):
			out.append(n)
	return out

func _set_selection(nodes: Array) -> void:
	for n in selected:
		if is_instance_valid(n) and n.has_method("set_selected"):
			n.set_selected(false)
	selected = nodes.duplicate()
	for n in selected:
		if is_instance_valid(n) and n.has_method("set_selected"):
			n.set_selected(true)
	# 跨系统通知走 EventBus（ARCHITECTURE 第三章禁止 UI 直接 get_node 抓本控制器）
	EventBus.selection_changed.emit(selected)

# ---------- 输入：只是把屏幕坐标换成世界坐标后转调上面的 API ----------

# 世界坐标一律从**事件本身**推，不用 get_global_mouse_position()。
# 两者数学上完全等价（都是「canvas_transform 的逆变换 × 视口鼠标位置」），
# 但事件位置的版本让**合成鼠标事件**的自动化测试能走通同一条路径 ——
# 否则选择逻辑就绑死在真机上，headless 永远测不到它（真机出过一次单选/框选全失效）。
func _event_world_pos(event: InputEvent) -> Vector2:
	var m := event as InputEventMouse
	if m == null:
		return get_global_mouse_position()   # 理论上到不了，兜底
	return get_canvas_transform().affine_inverse() * m.position

func _unhandled_input(event: InputEvent) -> void:
	# ---- 放置模式优先接管世界输入（第九刀）----
	# 【必须全部 set_input_as_handled()】否则同一次右键会**既取消建造、又下移动令** ——
	#   右键在本函数末尾是「点敌方=攻击 / 点地面=移动」，不吞掉就是双发；
	#   左键同理，不吞掉会顺手改掉/清掉选中（下面那段就是框选逻辑）。
	#   放置模式之外的一切行为不变。
	var bm: BuildManager = GameManager.build_manager
	if bm != null and bm.is_placing():
		if event is InputEventMouseMotion:
			bm.update_ghost(_event_world_pos(event))
		elif event is InputEventMouseButton and event.pressed:
			if event.button_index == MOUSE_BUTTON_LEFT:
				bm.confirm_place(_event_world_pos(event))
			elif event.button_index == MOUSE_BUTTON_RIGHT:
				bm.cancel_place()
		elif event.is_action_pressed("ui_cancel"):
			# Esc 用**内建 action** ui_cancel，不动 project.godot 的 [input] 段
			bm.cancel_place()
		# 抬起 / 其它事件也一并吞掉：_press_seen 没置位，退出放置模式后的那次抬起不会变成选中
		get_viewport().set_input_as_handled()
		return

	# ---- 攻击移动待命次优先接管世界鼠标输入（第十一刀）----
	# 【必须全部 set_input_as_handled()】与放置模式同理：不吞左键就会顺手把选中改掉，
	#   不吞右键就会**既取消待命、又下移动令**（双发）。
	if attack_move_armed:
		if event is InputEventMouseButton and event.pressed:
			if event.button_index == MOUSE_BUTTON_LEFT:
				issue_attack_move(_event_world_pos(event))
			elif event.button_index == MOUSE_BUTTON_RIGHT:
				cancel_attack_move()
		elif event.is_action_pressed("ui_cancel"):
			# Esc 用**内建 action** ui_cancel，不动 project.godot 的 [input] 段
			cancel_attack_move()
		# 抬起 / 其它事件也一并吞掉：_press_seen 没置位，退出待命后的那次抬起不会变成选中
		get_viewport().set_input_as_handled()
		return

	# ---- 技能瞄准待命（第十四刀批 2A）：第三段，结构与上面两段完全相同 ----
	# 【必须全部 set_input_as_handled()】同放置模式：不吞左键就会顺手改选中，不吞右键就会**既取消瞄准又下移动令**。
	if aim_mode != AimMode.NONE:
		if event is InputEventMouseButton and event.pressed:
			if event.button_index == MOUSE_BUTTON_LEFT:
				confirm_skill_aim(_event_world_pos(event))
			elif event.button_index == MOUSE_BUTTON_RIGHT:
				cancel_skill_aim()
		elif event.is_action_pressed("ui_cancel"):
			# Esc 用**内建 action** ui_cancel，不动 project.godot 的 [input] 段
			cancel_skill_aim()
		# 抬起 / 其它事件也一并吞掉：_press_seen 没置位，退出待命后的那次抬起不会变成选中
		get_viewport().set_input_as_handled()
		return

	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_press_seen = true
			_dragging = true
			_drag_start_world = _event_world_pos(event)
		else:
			if not _press_seen:
				return   # 没有配对的按下 → 这次抬起不属于世界，直接丢掉（见 _press_seen 注释）
			_press_seen = false
			_dragging = false
			if _box != null:
				_box.hide_rect()
			var end := _event_world_pos(event)
			if _drag_start_world.distance_to(end) < DRAG_THRESHOLD:
				select_at_world_point(end)                                  # 没拖动 = 单击
			else:
				select_in_world_rect(Rect2(_drag_start_world, Vector2.ZERO).expand(end))
		get_viewport().set_input_as_handled()

	elif event is InputEventMouseMotion and _dragging:
		if _box != null:
			_box.show_rect(Rect2(_drag_start_world, Vector2.ZERO).expand(_event_world_pos(event)))

	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		var p := _event_world_pos(event)
		# 选中基地 → 右键点地面 = **设集结点**（第十一刀）。
		# 基地没有 move_to，所以这一支原来对它是空操作；现在把语义明确成集结点，其余分支一切不变。
		if set_rally_point_if_base_selected(p):
			get_viewport().set_input_as_handled()
			return
		# 右键点敌方单位 = 攻击（指定目标）；点地面 = 移动。
		var enemy := enemy_at_world_point(p)
		if enemy != null:
			order_attack(enemy)
		else:
			issue_move_order(p)
		get_viewport().set_input_as_handled()

	elif event is InputEventKey and event.pressed and not event.echo:
		_handle_shortcut(event)

# 键盘快捷键：A = 攻击移动待命；Ctrl+数字 = 存编队；数字 = 调出编队。
# 只吞**命中的**那一个；没命中就放行，不把键盘全锁死。
#
# 【为什么修饰键在这里自己判，而不是注册 save / recall 两组 action】
#   InputEvent.is_action_pressed() 默认走 InputMap 的**非精确匹配**（exact_match = false），
#   而那条路径 **不比较修饰键** —— 绑了 Ctrl 的 formation_save_1 在"只按 1"时同样会命中，
#   两组 action 会互相串台（本轮实测：按 1 被当成"存编队"，调出编队永远不执行）。
#   所以：键位交给 action（将来可重绑），修饰键在这里显式判。
# 把「按技能键」转成「选中单位的技能释放」。**输入层只做键位映射与转调**，
# 技能能不能放（未学习 / 冷却中 / 没目标）由 SkillBook 判 —— 一处口径。
# 返回成功释放的单位数（自检可直接调这个函数，不必合成按键）。
# 按技能键：**SELF 类立即释放**；UNIT / POINT / DIRECTION 类**进入瞄准待命**（真正释放发生在 confirm_skill_aim）。
# 返回「本条按键直接释放成功的单位数」——0 不代表失败，可能是进入了待命（看 aim_mode）。
func cast_skill_on_selection(slot: int) -> int:
	var n := 0
	var needs_aim := false
	for u in selected:
		if u == null or not is_instance_valid(u) or not u.has_method("cast_skill_slot"):
			continue
		var book = u.skill_book() if u.has_method("skill_book") else null
		var sk: SkillData = null if book == null else book.skill_in_slot(slot)
		if sk != null and sk.target_mode != SkillData.TargetMode.SELF:
			needs_aim = true
			continue
		var r: Dictionary = u.cast_skill_slot(slot)
		if bool(r.get("ok", false)):
			n += 1
	if needs_aim:
		arm_skill_aim(slot)
	return n

func _handle_shortcut(event: InputEvent) -> void:
	if event.is_action_pressed(ACTION_ATTACK_MOVE):
		if arm_attack_move():
			get_viewport().set_input_as_handled()
		return
	# 技能：Q / W / R → 槽位 0 / 1 / 2（对**所有选中的英雄**下令：谁有技能谁放）
	for n in range(SKILL_SLOTS):
		if event.is_action_pressed(ACTION_SKILL_SLOT + str(n)):
			cast_skill_on_selection(n)
			get_viewport().set_input_as_handled()
			return
	var key_event := event as InputEventKey
	if key_event == null:
		return
	var with_ctrl: bool = key_event.ctrl_pressed
	for n in range(1, FORMATION_SLOTS + 1):
		if event.is_action_pressed(ACTION_FORMATION_SLOT + str(n)):
			if with_ctrl:
				save_formation(n)
			else:
				recall_formation(n)
			get_viewport().set_input_as_handled()
			return
