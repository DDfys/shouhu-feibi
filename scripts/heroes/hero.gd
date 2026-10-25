# scripts/heroes/hero.gd
# 英雄实体（「身体」）。等级/经验/技能点/成长台账全在 HeroProgress（「灵魂」）上：
# 换英雄节点时把同一个 hero_progress 挂上去即可，进度不丢。
class_name Hero
extends CharacterBody2D

@export var hero_data: HeroData              # 英雄白板模板
# 进度（灵魂）。RefCounted 不能 @export，由生成/换身体时赋值；留空则按 hero_data 自动新建。
var hero_progress: HeroProgress = null

@onready var sense_area: Area2D = $SenseArea  # 索敌感知半径：独立 Area2D，不和物理碰撞体混用
@onready var hurtbox: Area2D = $Hurtbox
@onready var hitbox: Area2D = $Hitbox
@onready var selection_ring: Node2D = get_node_or_null("SelectionRing")   # 选中圈（可为空）
@onready var attack_line: Node2D = get_node_or_null("AttackLine")         # 攻击线（可为空）
@onready var aura_ring: Node2D = get_node_or_null("AuraRing")             # 光环范围圈（第十三刀；只有选中时显示）

# ---------- 光环（第十三刀）----------
# 持有光环的单位每 0.25 秒把效果写进范围内目标的容器；离开范围删 key、死亡/离场主动清场。
# 逻辑全在 AuraEmitter（共用行为对象），这里只负责接线与「什么时候清」。
var _aura_emitter: AuraEmitter = null

# ---------- 技能（第十三刀 · 批 2）----------
# 主动技能：Q/W/R 三槽（E 槽显示被动光环）。等级 / 冷却 / 进行中的持续效果都在 SkillBook 上。
var _skill_book: SkillBook = null

var stats: StatBlock = StatBlock.new()       # 属性计算器

# ---------- 运行时效果容器（第十二刀）----------
# key = 来源 uid，value = Array[CardEffect]。**放节点、不放 HeroProgress**：
#   它是「这具身体当前被施加了什么」，而 HeroProgress 是灵魂（等级 / 经验 / 台账）——
#   换身体时丢掉容器里的东西是合理的；挂到灵魂上则会被状态机与自检的引用替换顺手带走。
var active_effects: Dictionary = {}
# 存活秒数：**节点自记、累加 delta**，不用墙钟（暂停 / 时间缩放 / headless 快跑下都跟游戏时间一致）。
var alive_time: float = 0.0
# 条件效果的检查节拍（秒）：TIME_AFTER 类条件**每秒检查一次**（累加形式，与 _attack_cd 同性质）。
const COND_CHECK_INTERVAL := 1.0
var _cond_tick: float = 0.0
# 上次做条件检查时的存活秒数（TIME_AFTER 的「上一跳值」，窗口 = [上次检查, 现在]）
var _last_cond_time: float = 0.0

# ---------- 操作层（第二刀：选中 + 移动）----------
@export var pick_radius: float = 24.0        # 选取半径：SelectionController 的单击/框选命中用
@export var arrive_radius: float = 4.0       # 到达判定半径

var move_target: Vector2 = Vector2.ZERO      # 右键下令的目标点
# 【寻路】（第十六刀批 6）玩家单位的导航代理 ✓ —— ⚠️ **怪不加**：怪走固定路线、路面是禁区，
#   这是既定设计（game_map.gd 顶部那段 ✓）；这里只服务「玩家给英雄 / 兵下令」✓
var _nav_agent: NavigationAgent2D = null
var _has_move_order := false
# 移速：第五刀起从 StatBlock **最终值**刷新（见 _refresh_combat_copies），不再读 hero_data 原始值。

# 当前外观节点（第十四刀批 2B）。换形态时**必须先 free 掉它**，否则会越换越多层。
# 可见性不归它管：死亡隐藏由 _apply_state 负责（关碰撞 / 感知 / 行为），两者不重叠。
var _visual: Node = null

# ---------- 当前形态白板（第十四刀批 2B）----------
# 【灵魂与身体】`HeroProgress.hero_data` 是**灵魂的白板**（等级 / 经验数学用它，永久变身时才换）；
# `_form_data` 是**这具身体现在的白板** —— 数值 / 技能集 / 光环集 / 视觉全部读它。
# 临时变身只改 `_form_data`（灵魂一字不动），永久变身两个都改。默认恒等于灵魂白板。
var _form_data: HeroData = null

# 临时变身状态（第十四刀批 2B）。空字典 = 没在变身。
# 快照内容见 transform_to()：形态白板 / 技能列表+等级+冷却+进行中的持续效果 / 光环清单。
var _transform: Dictionary = {}

# 身体是否已就绪（`_ready` 走完）。卡的一次性动作只在就绪后触发（见 _ready 里的注释）
var _ready_done := false
# 仍然是「重算时刷一次」，不是每帧查 —— 每帧零开销。
var _move_speed: float = 0.0

# ---------- 战斗（第三刀：攻击 + 受击）----------
# 战斗层用 "enemies" 组找目标（自动索敌）。字符串必须与 enemy.gd 的 GROUP_ENEMIES 一致。
const GROUP_ENEMIES := "enemies"

# 占位贴图的显示边长。现有 icon（a123.png）是 1536×1536 —— 不缩放的话一张贴图铺满整个屏幕。
# 与 enemy.gd 的 DEBUG_SPRITE_SIZE 必须保持一致。
const DEBUG_SPRITE_SIZE := 48.0

# 攻防 / 攻速 / 射程：同样由 _refresh_combat_copies() 从 StatBlock **最终值**刷新。
var max_hp: float = 0.0
var current_hp: float = 0.0
var attack_power: float = 0.0
var defense: float = 0.0
var attack_range: float = 0.0

var attack_target: Node = null      # 右键指定的目标，优先于自动索敌
var _attack_interval: float = INF   # INF = 不攻击（攻速 <= 0）
var _attack_cd: float = 0.0

var _cond_runner: ConditionRunner = null   # 【批 14-B】条件效果（五类单位共用对象 ✓ 英雄的路径也迁过来了 ✓）
var _cond_last_ratio: float = 1.0

func _ready() -> void:
	# War3 式俯视角，不要用默认的 Grounded
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING

	# 【寻路】（第十六刀批 6）：玩家单位挂一个导航代理 ✓
	#   · `avoidance_enabled = false` ✗ —— 单位互推已经由 `Crowd` 负责（第十六刀批 4 ✓）；
	#     再开 RVO 就是**两套避让**打架 ✓ 会互相推 ✗
	#   · 期望距离跟 `arrive_radius` 挂钩 ✓ 免得代理和移动逻辑对「到了没」判断不一致 ✗
	_nav_agent = NavigationAgent2D.new()
	_nav_agent.name = "NavAgent"
	_nav_agent.avoidance_enabled = false
	# ⚠️ 拐点推进半径**不能太小** ✗ —— 贴墙绕行时够不到拐点就一直不推进 ✓（实测卡死在离目标 172 处 ✓）
	_nav_agent.path_desired_distance = maxf(20.0, arrive_radius)
	_nav_agent.target_desired_distance = maxf(2.0, arrive_radius * 0.5)
	add_child(_nav_agent)
	# 【批 14-B】条件副手就位（判定/写容器/卡的 TOGGLE 全在 ConditionRunner ✓ 本文件不再写第二份 ✗）
	_cond_runner = ConditionRunner.new()
	_cond_runner.setup(self)
	_cond_last_ratio = 1.0

	if hero_progress == null:
		hero_progress = HeroProgress.new()
	if hero_progress.hero_data == null:
		hero_progress.hero_data = hero_data
	_form_data = hero_progress.hero_data      # 初始形态 = 灵魂白板（临时变身只改它，见 _form_data 注释）
	# （原来这里写 `hero_progress.body = self` ✓ 收尾批已连同那个死字段一起删掉 ✓）

	# 入组写在代码里（不写 .tscn）：主场景里的、F3 生成的、自检造的英雄都会自动进组。
	# 分组规则见 ARCHITECTURE 第十四章。
	add_to_group("selectable")   # 所有可选对象
	add_to_group("unit")         # 框选优先档：英雄、兵
	add_to_group("heroes")       # 怪物索敌用
	add_to_group("units_all")    # 吃属性层的单位（第十三刀：光环 / 技能按这个组查范围）
	set_selected(false)

	# 关键：先主动同步一次当前天赋格状态，再连信号。
	# 中途召唤 / 复活的英雄，必须在连上信号之前就吃到已经拥有的卡。
	# 移速 / 攻防 / 攻速 / 射程由 recalculate_stats() → _refresh_combat_copies() 从 StatBlock 最终值刷新，
	# 不再从 hero_data 抄原始值（第五刀）。
	recalculate_stats()
	current_hp = max_hp
	_setup_auras()
	_setup_skills()

	_apply_visual(_form_data)

	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)
	EventBus.hero_state_changed.connect(_on_hero_state_changed)

	if GameManager.hero_states != null:
		GameManager.hero_states.register(hero_progress)
	_apply_state(hero_progress.state)

	# 【卡的一次性动作放在 _ready **最末尾**（批次 B 修）】身体彻底就绪才触发：
	#   ① `recalculate_stats()` 那次太早（`current_hp` 还没初始化）；
	#   ② `_apply_state()` 的首跳更晚 —— 它的复活分支会 `current_hp = max_hp`，
	#      而 `_applied_state` 初值 -1 ⇒ 出生这一跳被当成「复活」⇒ 早触发的伤害又被补满 ✗（实测 Z64：台账记了、血没掉）。
	#   台账在灵魂侧，重复调用不会二次触发 ✓
	_ready_done = true
	_check_card_actions(_active_cards(_owner_player()))

# 应用外观（**唯一入口**：_ready 与变身都走它）。
# 表现：优先 model_scene；没有就退回 icon 占位。
# 【必须有这个兜底】hero.tscn 里**只有碰撞体和默认隐藏的选中圈 / 攻击线**，没有贴图 ——
# 不加占位的话真机上英雄是**完全隐形**的（第五刀真机反馈踩到）。
# 占位用，**不属于战斗逻辑**：真正的外观走 model_scene；icon 本身是给 UI / 图鉴用的。
#
# 【为什么必须存 _visual 引用（批 2B 前置改动）】原来这里是「加完就丢」——
# 换形态时找不到旧节点 → 旧模型留在场上、新模型叠上去，换几次叠几层。
# 【queue_free 是延迟释放】调用后旧节点要到本帧结束才消失；同一帧内连换两次也是安全的（第二次 free 同一节点无害），
# 但**断言外观数量时要等一帧**（自检里已注意）。
func _apply_visual(d: HeroData) -> void:
	if _visual != null and is_instance_valid(_visual):
		_visual.queue_free()
	_visual = null
	if d == null:
		return
	if d.model_scene != null:
		_visual = d.model_scene.instantiate()
	elif d.icon != null:
		_visual = make_placeholder_sprite(d.icon)
	if _visual != null:
		add_child(_visual)

# 只读入口（自检 / 调试）：当前外观节点、当前形态白板（批 2B 起 _form_data 才是形态）
func visual_node() -> Node:
	return _visual

# 当前形态白板（UI / 自检读它，别读 hero_progress.hero_data —— 那是灵魂口径）
# 【统一访问器（第十五刀 U2-改）】命令卡 / 面板只问能力，**不问「你是什么类型」**：
#   · `unit_data()`   —— 它的白板（技能 / 光环 / 能造什么，全在这一份数据里）
#   · `unit_owner_id()` —— 谁的单位（决定命令卡能不能点：不是你的单位照样显示，只是置灰 ✓ war3 同款）
func unit_data() -> UnitData:
	return _form_data

func unit_owner_id() -> int:
	return 0 if hero_progress == null else hero_progress.owner_peer_id
func form_data() -> HeroData:
	return _form_data

# 当前光环集（技能栏被动格用）：形态光环 + 天赋授予光环（与发射器同一份口径 ✓ 不在两处各写一遍）
func current_auras() -> Array:
	return _aura_list()

# ---------- 变身（第十四刀批 2B）----------

# 变身过渡（第十五刀批次 D · 表现层）：换形态瞬间来一下白色闪光，0.35 秒衰减回正常。
# ⚠️ **只改 modulate，不改 scale** —— 缩放会连带改变 hurtbox/hitbox 的碰撞形状（表现层绝不能影响判定）✓
const TRANSITION_TIME := 0.35
var _transition_left := 0.0

func is_transitioning() -> bool:
	return _transition_left > 0.0

func _start_transition() -> void:
	_transition_left = TRANSITION_TIME
	modulate = Color(1.6, 1.6, 1.6, 1.0)

# 每帧衰减（在 _physics_process 顶部调用；死亡早退之前也要走完 —— 与变身计时器同一位置）
func _tick_transition(delta: float) -> void:
	if _transition_left <= 0.0:
		return
	_transition_left -= delta
	var t: float = clampf(_transition_left / TRANSITION_TIME, 0.0, 1.0)
	modulate = Color(1.0, 1.0, 1.0).lerp(Color(1.6, 1.6, 1.6), t)
	if _transition_left <= 0.0:
		modulate = Color.WHITE

func is_transforming() -> bool:
	return not _transform.is_empty()

# 变身入口（唯一）：由 `TransformEffect.execute()` 转交过来 ——
# 天赋触发（第十五刀）将来也走这里，不另写一条路。
#   duration > 0 → 临时（快照 + 到期恢复）；= 0 → 永久（换英雄，不恢复）
# 返回 {ok, reason?, form, permanent, refunded}
func transform_to(data: UnitData, duration: float, mode: int = TransformEffect.SkillMode.REPLACE) -> Dictionary:
	if data == null or not (data is HeroData):
		return {"ok": false, "reason": "not_hero_data"}
	if is_transforming():
		return {"ok": false, "reason": "transforming"}      # 变身期间拒绝第二次（与 cast_block_reason 同一口径）
	if data == _form_data:
		return {"ok": false, "reason": "same_form"}
	_start_transition()        # 表现层：换形态瞬间闪一下（批次 D；只改 modulate，不影响判定）
	var target: HeroData = data
	return _transform_temp(target, duration, mode) if duration > 0.0 else _transform_permanent(target)

# 永久变身（duration = 0）：换英雄。
# 【灵魂数据一字不动】等级 / 经验 / 技能点 / 成长台账 / owner_peer_id / state 全部保留 ——
#   **唯一被换掉的就是 hero_data 本身**（它就是「当前是哪位英雄」的载体）。
# 技能点按「已花多少退多少」返还（`SkillBook.spent_points()`，按 cost×等级 算）。
func _transform_permanent(target: HeroData) -> Dictionary:
	var refunded := 0
	if _skill_book != null:
		refunded = _skill_book.spent_points()
		_skill_book.clear_all()      # ① 撤回 skill:* 写在别人身上的（重建后 _casts 就没了，不清会永久残留）
	_aura_emitter_clear()            # ② 撤回旧形态的 aura:*
	_skill_book = null
	_aura_emitter = null
	hero_progress.hero_data = target # ③ 灵魂白板换掉
	_form_data = target              # ④ 形态白板跟上
	_clear_form_effects()            # ⑤ 清掉当前形态的 cond:*（新形态重新触发；card:* 不动）
	_setup_skills()                  # ⑥ 重建技能书（全部未学习）
	_setup_auras()                   # ⑦ 重建光环发射器
	_apply_visual(target)            # ⑧ 换外观（旧节点 _apply_visual 里 free）
	if refunded > 0:
		hero_progress.skill_points += refunded
		recalculate_stats()
		EventBus.skill_points_changed.emit(hero_progress.instance_id, hero_progress.skill_points)
	else:
		recalculate_stats()
	EventBus.hero_form_changed.emit(hero_progress.instance_id, target.id, true)
	print("[Hero] %s 永久变身 → %s（返还技能点 %d，当前 %d）" % [name, target.id, refunded, hero_progress.skill_points])
	return {"ok": true, "form": target.id, "permanent": true, "refunded": refunded}

# 清掉当前形态自己的条件效果条目（`cond:*`）。
# 【三类条目处理不同（用户定稿）】cond = 当前形态的产物 → 清；card = 灵魂的产物 → 不清（重算会重建）；
#   aura / skill = 由发射器 / 技能书追踪 → 换形态时各自 clear_all()。
func _clear_form_effects() -> void:
	var dead: Array = []
	for k in active_effects.keys():
		# 【批 14-B】当前形态的产物有两类：ONCE 的 `cond:*` ✓ 与单位自身 TOGGLE 的 `gate:uni:*` ✓
		#   卡的 `card:*` 是**灵魂产物** → 不清 ✓（重算会按当前卡重建 ✓）
		if String(k).begins_with("cond:") or String(k).begins_with("gate:uni:"):
			dead.append(k)
	for k in dead:
		active_effects.erase(k)

func _aura_emitter_clear() -> void:
	if _aura_emitter != null:
		_aura_emitter.clear_all()

# 临时变身（duration > 0）：快照 → 换形态 → 计时 → 到期恢复。
# 【快照存什么】形态白板 / **技能书对象本身**（等级、冷却、进行中的持续效果都在书上，直接留引用最不容易出错）/
#   光环发射器对象 / 剩余秒数。变身期间拒绝重入（`cast_block_reason` 的 transforming）→ 期间没人会动这些对象 ✓
# 【到期在哪计时】`_physics_process` 里、**死亡早退之前** —— 否则英雄一死变身就永远不会到期。
# 【变身期间学技能花的点】到期时按临时技能书的实际花费退还（变身结束技能就没了，点不该白花）。
func _transform_temp(target: HeroData, duration: float, mode: int) -> Dictionary:
	var snap_form: HeroData = _form_data
	var snap_book: SkillBook = _skill_book
	var snap_emitter = _aura_emitter
	_aura_emitter_clear()                    # 旧形态的 aura:* 立刻撤（新形态起新 emitter）
	_form_data = target
	if mode == TransformEffect.SkillMode.ADD:
		# ADD：原技能保留 + 目标形态技能附加到空闲槽（base = 变身前那本技能列表，extra = 目标形态技能）
		var prev: Array = snap_book.skills if snap_book != null else []
		_rebuild_skill_book(prev, target.skills)
	else:
		_skill_book = null
		_setup_skills()                              # REPLACE：技能集整体来自新白板（+ 天赋授予照旧补进来）
	_aura_emitter = null
	_setup_auras()                                   # 光环集也来自新白板（临时变身里光环没有 ADD/REPLACE 之分）
	_clear_form_effects()                            # cond:* 清掉（card:* 不动）
	_apply_visual(target)
	_transform = {"form": snap_form, "book": snap_book, "emitter": snap_emitter,
		"remain": duration, "target_id": target.id, "mode": mode}
	recalculate_stats()
	EventBus.hero_form_changed.emit(hero_progress.instance_id, target.id, false)
	print("[Hero] %s 临时变身 → %s（%s 秒，技能模式 %s）" % [name, target.id, str(duration), ("ADD" if mode == TransformEffect.SkillMode.ADD else "REPLACE")])
	return {"ok": true, "form": target.id, "permanent": false, "duration": duration, "mode": mode, "refunded": 0}

# 结束临时变身：退还临时书里花掉的点 → 撤掉临时书写出去的 skill:* → 换回快照（形态 / 技能书 / 光环发射器 / 视觉）。
func end_transform() -> Dictionary:
	if _transform.is_empty():
		return {"ok": false, "reason": "not_transforming"}
	var snap: Dictionary = _transform
	var refunded := 0
	if _skill_book != null and _skill_book != snap.get("book"):
		refunded = _skill_book.spent_points()
		_skill_book.clear_all()                  # 临时书写出去的 skill:* 必须撤（书一换就没人追踪了）
	if refunded > 0:
		hero_progress.skill_points += refunded
	_form_data = snap.get("form")
	_skill_book = snap.get("book")
	_aura_emitter = snap.get("emitter")
	_clear_form_effects()
	_apply_visual(_form_data)
	_transform = {}
	recalculate_stats()
	if refunded > 0:
		EventBus.skill_points_changed.emit(hero_progress.instance_id, hero_progress.skill_points)
	EventBus.hero_form_changed.emit(hero_progress.instance_id, _form_data.id if _form_data != null else "", false)
	print("[Hero] %s 变身结束 → 恢复 %s（退还技能点 %d）" % [name, (_form_data.id if _form_data != null else "?"), refunded])
	return {"ok": true, "form": _form_data.id if _form_data != null else "", "refunded": refunded}

func _exit_tree() -> void:
	_clear_auras()    # 光环：身体没了，写出去的 key 必须撤回（否则目标永久吃加成）
	_clear_skills()   # 技能同理
	# 显式断开，防止 "previously freed instance"
	if EventBus.talent_slot_updated.is_connected(_on_talent_slot_updated):
		EventBus.talent_slot_updated.disconnect(_on_talent_slot_updated)
	if EventBus.hero_state_changed.is_connected(_on_hero_state_changed):
		EventBus.hero_state_changed.disconnect(_on_hero_state_changed)
	if GameManager.hero_states != null:
		GameManager.hero_states.unregister(hero_progress)

# 天赋格变化：重算属性 **+ 重建技能书**（第十五刀 15.2 —— 卡带授予技能时，技能要随之进出；
# 同名技能的等级 / 冷却由 adopt_from 接管，不会因为加一张卡就清零）
func _on_talent_slot_updated(_cards: Array) -> void:
	recalculate_stats()
	if hero_progress != null and hero_progress.state == HeroProgress.HeroState.ALIVE:
		_rebuild_skill_book()
		_refresh_auras()      # 卡也可能授予光环（A2）：清单变了就重建发射器

# hero_id 是 **HeroProgress.instance_id**（每个灵魂唯一、换身体不变），不是 owner_peer_id。
# 【第八刀修的 bug】发 owner_peer_id 时，同一个玩家的多个英雄分不开 ——
# main.tscn 的 HeroA / HeroB 都属于本地玩家 0，A 一死会把 B 一起隐身。
func _on_hero_state_changed(hero_id: int, new_state: int) -> void:
	if hero_progress != null and hero_id == hero_progress.instance_id:
		_apply_state(new_state)

# ---------- 经验与升级 ----------

# 加经验。**这是唯一正确的经验入口** —— HeroProgress.add_exp() 自己不触发重算。
# 数值改动都在 HeroProgress 上，这里只负责编排：先广播经验变化，升级了再重算 + 广播升级。
#   · hero_exp_changed 每次都发（面板要刷经验条，即使这次没升级）
#   · hero_leveled_up 只在升级时发；**重算必须跟着升级走**，否则成长卡不生效
func add_exp(amount: int) -> int:
	if hero_progress == null:
		return 0
	var gained := hero_progress.add_exp(amount)
	EventBus.hero_exp_changed.emit(hero_progress)
	if gained > 0:
		recalculate_stats()
		EventBus.hero_leveled_up.emit(hero_progress)
	return gained

# ---------- 属性计算 ----------

# 唯一的属性入口。顺序：
#   1) 台账同步（只增不重写）
#   2) 白板 = 白板值 + 等级成长 + 台账追溯（**力敏智换算不在这里做**）
#   3) 卡牌 / 被动经 StatBlock.apply 进**三个池**：白字固定值 / 百分比桶 / 绿字固定值
#   4) StatBlock.recalculate 内部按**固定顺序**出最终值（换算吃的是**最终力敏智**，见那边的注释）
#   5) 刷新战斗层读数（移速 / 攻防 / 攻速 / 射程）
func recalculate_stats() -> void:
	if _form_data == null:
		return
	var p := _owner_player()
	if p == null or p.talent_slot == null:
		return

	var active_cards: Array = _active_cards(p)

	# 1) 先同步成长台账（读 cards ∪ removed_cards；移除 = 收起，仍参与求值）。
	#    过滤只看 target_* 与 unit_type/primary_attr/unit_id，base_stats 不参与 _matches，
	#    所以这里用空基础值构造上下文即可。
	hero_progress.sync_growth_ledger(active_cards, hero_progress.current_level, _make_unit_context({}))

	# 2) 再算白板（必须排在台账同步之后，否则台账变更会晚一次重算才生效）：
	#    白板 + 等级成长 + 台账追溯。
	#    **力敏智换算不在这里做** —— 它夹在「白字固定值」和「百分比」之间，搬进 StatBlock.recalculate 了。
	var base := _compute_base_stats()

	# 2.5) 卡的一次性动作（第十五刀 15.4）：英雄**第一次持有**这张卡时执行一次，台账在灵魂侧 ✓
	_check_card_actions(active_cards)

	# 3) 计算用上下文（base_stats 只是快照，计算器不读它）
	var ctx := _make_unit_context(base)

	# 【批 14-B 迁移】卡的**持续条件**（TOGGLE）交给 ConditionRunner 的 `sync_toggles()` ✓
	#   key 仍是老的 `card:<id>:<trigger>:<param>` ✓（Y12 / Y13 / Z48 的断言一条都不用改 ✓）
	#   单位自身的 TOGGLE 用 `gate:uni:` ✓；ONCE 的 `cond:` **绝不清** ✓
	if _cond_runner != null:
		_cond_runner.sync_toggles()

	stats.clear_modifiers()
	# 百分比成长：进 (属性, source_uid) 桶，uid = 来源卡 id（同卡相加、不同卡相乘）；
	# 点数→小数统一走 StatBlock.points_to_ratio
	var pct_growth: Dictionary = hero_progress.growth_percent_points_by_source()
	for gcid in pct_growth:
		var per_stat: Dictionary = pct_growth[gcid]
		for st in per_stat:
			stats.add_percent(st, StatBlock.points_to_ratio(float(per_stat[st])), String(gcid))
	# 三类来源**逐条进池**（出厂被动 → 天赋卡 → 运行时容器），uid 决定分桶 —— 统一走一个视图
	for s in _collect_effect_sources(active_cards):
		_apply_source(s["effects"], s["uid"], ctx)

	# 计算全在 StatBlock 内部，顺序：base → +白字固定值 → 力敏智×百分比 → **用最终力敏智做换算** →
	# 派生属性×百分比 → +绿字固定值 → 最终值。换算在百分比**之后**（力量 264 就该给 264 攻击）。
	stats.recalculate(base, _primary_attr())
	# 【批 34-M】**天赋上限**从属性同步到卡槽 ✓（用户：卡槽上限 = 天赋上限 ✓ 同一个概念 ✓）
	#   注意 =（不是 +=）✓ —— 重算必须**重写** ✓ 否则每次重算都会叠一份 ✗
	p.talent_slot.bonus_slots = int(round(float(stats.get_final(StatBlock.StatType.TALENT_CAP))))

	# 战斗层读数从最终值刷新（不是每帧查）
	_refresh_combat_copies()

# 「这个英雄身上有哪些效果来源」的**统一视图**（第十二刀）：重算与自检 / 调试共用同一份。
# 返回 [{uid, effects}]，顺序 = 应用顺序（出厂被动 → 天赋卡 → 运行时容器）。
# ⚠️ **不能展平成一个 Array[CardEffect]**：uid 决定百分比桶「同 uid 相加、不同 uid 相乘」，
#   丢掉 uid 会让两张不同来源的 +50% 从**相乘**退化成**相加**。
# ⚠️ uid 用 **card.id**（同名卡相加），**不是**台账的 instance_uid（那是「一次登记」的标识）——
#   两套 uid 语义不同，见 ARCHITECTURE §十三。
# 【批 34-M】幸运 ✓（用户定义：影响 5 选 1 里 SP/EX 出现率 ✓ 略微 ✓；还影响彩蛋卡入池概率 ✓ 极微 ✓）
#   读**最终值** ✓ 不看拷贝字段 ✗
func luck() -> float:
	if stats == null:
		return 0.0
	return float(stats.get_final(StatBlock.StatType.LUCK))

func _collect_effect_sources(active_cards: Array = []) -> Array:
	var out: Array = []
	if _form_data == null:
		return out
	var d: HeroData = _form_data
	out.append({"uid": d.id + ".passive", "effects": d.passive_effects})
	# 天赋授予的**被动技能**（PASSIVE 档）的 effects 也当常驻被动（第十五刀批次 B）——
	# 不这样处理的话，技能栏那个被动格就只是装饰 ✗（技能不释放 = 效果永远不生效）
	for ps in passive_granted_skills():
		if ps != null and not ps.effects.is_empty():
			out.append({"uid": ps.id() + ".passive", "effects": ps.effects})
	for card in active_cards:
		if card != null:
			out.append({"uid": card.id, "effects": card.effects})
	for uid in active_effects.keys():
		out.append({"uid": String(uid), "effects": active_effects[uid]})
	return out

# 血量比（第十二刀）：条件效果与容器都用它 —— 与 Enemy.hp_ratio 同口径。
# ⚠️ **血上限还没算出来时返回 1.0，不是 0.0**：`_ready` 里 `recalculate_stats()` 排在 `current_hp = max_hp`
#   之前，那一刻 `max_hp == 0` —— 若返回 0，卡的 `HP_BELOW` 条件会在**出生那一瞬间**成立，
#   写进一个幻影加成、直到下一次重算才被清掉（实测：满血英雄攻击被多乘 1.5，
#   自检 T3/V3 因此偶发假失败）。「还没算出血量」不是「濒死」。
func hp_ratio() -> float:
	return 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)

# 条件检查（第十二刀）：**单位自身的条件是一次性、永久**（触发过就不再检查、回血也不撤销）。
# 判定逻辑全在 ConditionalEffect 的静态函数里，这里只负责「取当前值 → 写容器 → 重算」。
func _check_conditions(trigger: int, prev_value: float) -> void:
	# 【批 14-B 迁移】判定与写容器全交给 ConditionRunner ✓ 本函数只剩「把触发面转成 runner 的两个入口」✓
	if _cond_runner == null:
		return
	if trigger == EffectCondition.TriggerType.TIME_AFTER:
		_cond_runner.tick(0.0)          # 只评估 ✓ 存活秒数以宿主为准 ✓
	else:
		_cond_runner.notify_hp(prev_value)

# 天赋格的 cards + 收容所的 removed_cards。
# 移除 = 从面板收起、释放格子，效果仍在（所以两边都要读）；进化才会让旧卡彻底消失。
func _active_cards(p: PlayerData) -> Array:
	var out: Array = []
	out.append_array(p.talent_slot.cards)
	out.append_array(p.talent_slot.removed_cards)
	return out

# 构造 unit_context 纯数据快照：不持有 hero_progress / hero_data 的引用
func _make_unit_context(base: Dictionary) -> Dictionary:
	var pid: int = hero_progress.owner_peer_id
	return StatBlock.make_context(
		base,
		_primary_attr(),
		UnitData.UnitType.HERO,
		_form_data.id,
		pid,
		pid,   # 英雄读的是自己玩家的天赋格 → 效果来源就是自己
		alive_time   # 快照字段（CTX_ALIVE_TIME）：TIME_AFTER 判定读节点字段，这里只是把状态带进上下文
	)

# 白板属性 = HeroData 原始值 + 等级成长 + 台账追溯，**不做力敏智换算**
# （换算搬进 StatBlock.recalculate 了，因为它要读「最终力敏智」）。
# 注意这里读的是**当前形态白板** `_form_data`（默认 = 灵魂白板），不是 @export 的 hero_data。
func _compute_base_stats() -> Dictionary:
	var d := _form_data
	var lv := hero_progress.current_level
	var out := {
		StatBlock.StatType.MAX_HP: d.max_hp,
		StatBlock.StatType.HP_REGEN: 0.0,
		StatBlock.StatType.ATTACK: d.attack,
		StatBlock.StatType.DEFENSE: d.defense,
		StatBlock.StatType.MOVE_SPEED: d.move_speed,
		StatBlock.StatType.ATTACK_SPEED: d.attack_speed,
		StatBlock.StatType.ATTACK_RANGE: d.attack_range,
		StatBlock.StatType.SKILL_DAMAGE: 0.0,
		StatBlock.StatType.COOLDOWN_REDUCTION: 0.0,
		# 批 13-A：四个新属性（**这三份 base 字典都要有** ✗ —— 少一份，StatBlock 就会报「没有键 14」✓）
		StatBlock.StatType.CRIT_CHANCE: 0.0,
		StatBlock.StatType.CRIT_DAMAGE: 0.0,
		StatBlock.StatType.LIFESTEAL: 0.0,
		StatBlock.StatType.DODGE: 0.0,
		# 批 34：三个新属性（**三份 base 字典都要有** ✗ 少一份就崩 ✓）
		StatBlock.StatType.EXP_GAIN: 0.0,
		StatBlock.StatType.PHYSICAL_PEN: 0.0,
		StatBlock.StatType.MAGIC_PEN: 0.0,
		StatBlock.StatType.TRAINING_SPEED: 0.0,   # 批 34-I（修炼速度 ✓ 武学系统）
		StatBlock.StatType.TALENT_CAP: 0.0,       # 批 34-M（天赋上限 ✓）
		StatBlock.StatType.LUCK: 0.0,             # 批 34-M（幸运 ✓）
		StatBlock.StatType.FINAL_DAMAGE: 0.0,     # 批 34-O（最终伤害 ✓）
		StatBlock.StatType.DAMAGE_REDUCTION: 0.0, # 批 34-O（受伤减免 ✓）
		StatBlock.StatType.FIXED_PEN: 0.0,        # 批 34-O（固定穿透 ✓）
		StatBlock.StatType.ENEMY_COUNT: 0.0,      # 批 6.18
		StatBlock.StatType.ENEMY_STRENGTH: 0.0,
		StatBlock.StatType.KILL_GOLD: 0.0,        # 批 6.20（击杀金币 ✓）
		# 【批 6.17 修】**这行被我误删过** ✗ —— 删重复的 LIFESTEAL 时块范围算错 ✗ → 力量键缺失 ✓ → 运行期崩 ✓
		StatBlock.StatType.STR: d.strength + float(lv - 1) * d.str_growth,
		StatBlock.StatType.AGI: d.agility + float(lv - 1) * d.agi_growth,
		StatBlock.StatType.INT: d.intelligence + float(lv - 1) * d.int_growth,
	}
	# 固定值成长追溯：Σ (当前等级 - retroactive_level) × 成长值（覆盖所有真实属性）
	for st in StatBlock.StatType.values():
		if StatBlock.is_concrete(st):
			out[st] = float(out[st]) + hero_progress.growth_bonus_for(st)
	return out

# 主属性：只有它给「每点 +1 攻击」。取值必须落在力/敏/智之内，否则换算整段会被跳过
# （data/units/*.tres 曾经写成 0=MAX_HP，导致力量涨了攻击不动 —— 自检 P1 现在就守这条）。
func _primary_attr() -> int:
	var d := _form_data
	return StatBlock.StatType.STR if d == null else d.primary_attr

# 战斗层读数：从 StatBlock 的**最终值**刷新（第五刀）。
# 只重算时刷一次，不是每帧查 —— 每帧零开销，调用方（战斗/移动）拿到的仍然是普通 float。
func _refresh_combat_copies() -> void:
	_move_speed = stats.get_final(StatBlock.StatType.MOVE_SPEED)
	max_hp = stats.get_final(StatBlock.StatType.MAX_HP)
	attack_power = stats.get_final(StatBlock.StatType.ATTACK)
	defense = stats.get_final(StatBlock.StatType.DEFENSE)
	attack_range = stats.get_final(StatBlock.StatType.ATTACK_RANGE)
	# 攻速走 Combat —— 它读的是 StatBlock **最终攻速**，不是 hero_data.attack_speed 原始值
	_attack_interval = Combat.attack_interval(stats.get_final(StatBlock.StatType.ATTACK_SPEED))
	# 血量上限可能因为卡的变动而变小 → 把当前血量夹回来（出生满血由 _ready 负责）
	if current_hp > 0.0:
		current_hp = minf(current_hp, max_hp)

# 过滤 + 计算全部交给 StatBlock（apply 是唯一计算入口，_matches 是唯一过滤点）。
# 那段「逐条 apply → 三个池」的循环已经收敛到 StatBlock.apply_all()（第九刀）——
# 塔 / 兵走的是同一份，不再各写一遍。桶 key = source_uid（同名卡相加、不同卡相乘）。
func _apply_source(effects: Array, source_uid: String, ctx: Dictionary) -> void:
	# 【批 34-I】把「**这张卡自己的层数**」放进 context ✓（stat_block 因此不用依赖 GameManager ✓）
	#   uid 可能带后缀（`<id>.passive` ✓）→ 取前段 ✓；非武学卡 = 0 层 ✓
	var cid := source_uid
	if cid.find(".") >= 0:
		cid = cid.substr(0, cid.find("."))
	var layers := 0
	var pl = _owner_player()
	if pl != null and pl.talent_slot != null:
		layers = pl.talent_slot.get_card_layers(cid)
	var ctx2 := ctx.duplicate()
	ctx2[StatBlock.CTX_CARD_LAYERS] = layers
	StatBlock.apply_all(stats, effects, source_uid, ctx2)

# 这个英雄属于哪个玩家 —— 天赋格挂在 PlayerData 上，所以属性计算要先找到它。
# owner_peer_id 默认 0 = 本地玩家。
func _owner_player() -> PlayerData:
	if hero_progress == null:
		return null
	return GameManager.players.get(hero_progress.owner_peer_id)

# ---------- 状态 ----------

# 上一次应用过的状态，用来识别「复活这一跳」（非 ALIVE → ALIVE）。-1 = 还没应用过。
var _applied_state: int = -1

# 死亡中的身体（REVIVING / WAITING）：不参与物理、受击、索敌，也**不能被指挥**；复活时逐项还原。
#   · visible / 碰撞层 / 三个 Area —— 物理与表现
#   · selectable / unit —— 尸体不能被点选、不能下令（指挥一个看不见的单位是 bug）
#   · **heroes 组刻意保留** —— 「怪不追尸体」靠 is_dead()，不靠退组（两件事解耦）；
#     而且击杀经验按「死亡位置半径内**所有英雄**各得全额」发（DESIGN §七），阵亡中的英雄仍在名单里。
func _apply_state(state: int) -> void:
	var alive: bool = state == HeroProgress.HeroState.ALIVE
	var was_alive: bool = _applied_state == HeroProgress.HeroState.ALIVE
	_applied_state = state

	visible = alive
	set_collision_layer_value(2, alive)   # 2 = 英雄
	set_collision_mask_value(1, alive)    # 1 = 地形
	# 【批 6.7】**单位间碰撞** ✓ —— 原来只碰地形 ✗ → 英雄和兵/塔/怪**完全重叠** ✗
	set_collision_mask_value(2, alive)    # 2 = **英雄**（⚠️ 第一版漏了 ✗ → 两个英雄完美重叠 ✓ 用户截图证实 ✗）
	set_collision_mask_value(3, alive)    # 3 = 友方单位（兵 / 塔）
	set_collision_mask_value(4, alive)    # 4 = 敌方单位
	hurtbox.monitorable = alive
	hitbox.monitoring = alive
	sense_area.monitoring = alive

	if alive:
		if not is_in_group("selectable"):
			add_to_group("selectable")
		if not is_in_group("unit"):
			add_to_group("unit")
	else:
		remove_from_group("selectable")
		remove_from_group("unit")
		set_selected(false)   # 死掉的单位不该还挂着选中圈

	# 复活这一跳：满血回到场上，**位置不变**（原地复活。见 DESIGN §五.5.2 的第八刀说明：
	# 「回基地复活」需要复活点/落点规则，留后续单独一刀）。
	if alive and not was_alive:
		current_hp = max_hp
		attack_target = null
		_has_move_order = false
		velocity = Vector2.ZERO

# ---------- 选中 ----------
# 只影响表现（脚下的圈）。「谁被选中」是 SelectionController 的事，Hero 不判断。

func set_selected(v: bool) -> void:
	if selection_ring != null:
		selection_ring.visible = v
	# 光环范围圈：只有选中才显示（不选中时画一堆圈会污染画面）
	if aura_ring != null:
		aura_ring.visible = v and not aura_ring.ranges.is_empty()

# ---------- 光环（第十三刀）----------

# 从白板读光环清单，建发射器；没有光环就什么都不建（普通英雄零开销）。
func _setup_auras() -> void:
	var list := _aura_list()
	if list.is_empty():
		return
	_aura_emitter = AuraEmitter.new()
	_aura_emitter.setup(self, list)
	if aura_ring != null:
		aura_ring.set_ranges(_aura_emitter.ranges())

# 光环清单 = **形态光环 + 天赋授予光环**（第十五刀 A2；按 uid 去重，形态优先）。
# 与技能书组装同一个道理：形态是身体、天赋是灵魂 → 两条来源合起来才是「这个英雄现在开着的所有光环」。
func _aura_list() -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	if _form_data != null:
		for a in _form_data.auras:
			if a != null and not seen.has(a.uid()):
				seen[a.uid()] = true
				out.append(a)
	for g in _granted_auras():
		if not seen.has(g.uid()):
			seen[g.uid()] = true
			out.append(g)
	return out

# 天赋格授予的光环（灵魂侧，不跟形态走）：`_active_cards` 含收容所，同一个 uid 只取一份
func _granted_auras() -> Array:
	var p := _owner_player()
	if p == null or p.talent_slot == null:
		return []
	var out: Array = []
	var seen: Dictionary = {}
	for c in _active_cards(p):
		if c == null or c.auras.is_empty():
			continue
		for a in c.auras:
			if a == null or seen.has(a.uid()):
				continue
			seen[a.uid()] = true
			out.append(a)
	return out

# 天赋格变化时刷新光环发射器（先撤旧的，再按新清单重建）
func _refresh_auras() -> void:
	_aura_emitter_clear()
	_aura_emitter = null
	_setup_auras()

# 清场（死亡 / 移出场景时调用）：把写出去的光环 key 全部撤回。
func _clear_auras() -> void:
	if _aura_emitter != null:
		_aura_emitter.clear_all()

# ---------- 技能（第十三刀 · 批 2）----------

# 技能书组装（**唯一入口**，第十五刀 15.2 统一）：三个来源，顺序固定
#   ① base：形态技能（默认 = `_form_data.skills`；变身 ADD 模式传「变身前的技能列表」）
#   ② extra：变身 ADD 模式的目标形态技能（只填空槽，绝不覆盖）
#   ③ **天赋授予技能**（灵魂侧，永远最后补 —— 天赋不跟形态走）
# 旧书的等级 / 冷却 / 进行中效果由 `SkillBook.adopt_from()` 接管（同名技能等级不丢）✓
func _rebuild_skill_book(base: Array = [], extra: Array = []) -> void:
	var old: SkillBook = _skill_book
	var combined: Array = []
	var used: Dictionary = {}
	var src: Array = base if not base.is_empty() else ((_form_data.skills) if _form_data != null else [])
	for s in src:
		if s == null:
			continue
		combined.append(s)                       # 基础来源照旧全收（同槽重复由 SkillBook 警告，靠前者生效）
		used[s.normalized_slot()] = true
	for s in extra:
		_append_skill_free(combined, used, s)
	for g in _granted_skills():
		var gs: SkillData = g["skill"]
		var mode: int = int(g["mode"])
		if _has_skill(combined, gs.id()):
			continue                             # 同一个技能只留一份（先到者胜）
		if mode == CardData.SkillGrant.HIDDEN or mode == CardData.SkillGrant.PASSIVE:
			continue                             # 两档都**不占技能槽**（HIDDEN 不进栏；PASSIVE 进被动区、不能按出来）
		if mode == CardData.SkillGrant.REPLACE_SLOT:
			_remove_slot(combined, used, gs.normalized_slot())   # 替换槽：先把该槽腾出来
		_append_skill_free(combined, used, gs)
	var b := SkillBook.new()
	b.setup(self, combined)
	b.adopt_from(old)
	_skill_book = b

# 追加一个技能：优先用它自己的槽位，被占就找第一个空槽，全满则跳过并警告（**绝不覆盖**）
func _append_skill_free(combined: Array, used: Dictionary, s: SkillData) -> void:
	if s == null:
		return
	if _has_skill(combined, s.id()):
		return
	var slot: int = s.normalized_slot()
	var need_copy := false
	if used.has(slot):
		slot = -1
		for i in range(SkillData.SLOT_COUNT):
			if not used.has(i):
				slot = i
				break
		if slot < 0:
			push_warning("[Hero] 追加技能 %s 时 12 个槽位全满，已跳过（不覆盖原技能）" % s.id())
			return
		need_copy = true
	used[slot] = true
	if need_copy:
		var copy: SkillData = s.duplicate()     # 换槽位的必须复制：直接改会污染 .tres 里那份共享对象
		copy.slot_index = slot
		combined.append(copy)
	else:
		combined.append(s)

func _has_skill(list: Array, id: String) -> bool:
	for s in list:
		if s != null and s.id() == id:
			return true
	return false

# 腾出某个槽位（替换槽用）：把占用它的技能从列表里摘掉
func _remove_slot(combined: Array, used: Dictionary, slot: int) -> void:
	for i in range(combined.size() - 1, -1, -1):
		var s = combined[i]
		if s != null and s.normalized_slot() == slot:
			combined.remove_at(i)
	used.erase(slot)

# 天赋格授予的技能（灵魂侧）：`_active_cards` 含收容所（移除的卡效果保留）✓ 同一个 id 只取一份
# 卡的一次性动作：对每张「带 actions 且本英雄还没触发过」的卡执行一次。
# 【只在真的跑了的时候记账】护栏关掉行为效果时 `ActionRunner` 返回空数组 → **不记账** ✓
#   （否则开关会把「一次性」白白消耗掉，护栏轮里就再也测不出这条）✓
func _check_card_actions(active_cards: Array) -> void:
	if hero_progress == null or active_cards.is_empty():
		return
	# 【批 6.27 诊断】用户实测 `card2` 被**反复触发** ✗ 每次送 1 张绝世 ✗ 而台账只有读/写/声明 4 处 ✗ 没有 reset
	#   → 打印每次进来时的台账 ✓ 下一轮就能看出「有没有记账」✗
	if not _ready_done:
		return
	print("[dbg_actions] ", name, " 台账=", hero_progress.fired_card_actions.keys(), " 卡数=", active_cards.size())
	if hero_progress == null or active_cards.is_empty():
		return
	if not _ready_done:
		return                         # 身体还没就绪（_ready 中）→ 等末尾统一触发，避免动作被初始化抹掉
	for c in active_cards:
		if c == null or c.actions.is_empty():
			continue
		if hero_progress.fired_card_actions.has(c.id):
			continue
		var ctx := {
			"caster": self,
			"card": c,
			"level": hero_progress.current_level,
			"power": 1.0,
			"targets": [self],
		}
		var results: Array = ActionRunner.run_all(c.actions, ctx)
		if results.is_empty():
			continue                       # 被护栏挡住 / 没有可执行项 → 不算触发，下次还会试 ✓
		hero_progress.fired_card_actions[c.id] = true
		print("[Hero] %s 触发卡的一次性动作：%s（%d 条）" % [name, c.id, results.size()])

# 天赋授予的**被动技能**（PASSIVE 档）：进技能栏被动区、不占槽、不能按出来；
# 它们的 `effects` 由 `_collect_effect_sources` 当作常驻被动喂进属性层（见那里）✓
func passive_granted_skills() -> Array:
	var out: Array = []
	for g in _granted_skills():
		if int(g["mode"]) == CardData.SkillGrant.PASSIVE:
			out.append(g["skill"])
	return out

func _granted_skills() -> Array:
	var p := _owner_player()
	if p == null or p.talent_slot == null:
		return []
	var out: Array = []
	var seen: Dictionary = {}
	for c in _active_cards(p):
		if c == null or c.granted_skills.is_empty():
			continue
		for s in c.granted_skills:
			if s == null or seen.has(s.id()):
				continue
			seen[s.id()] = true
			out.append({"skill": s, "mode": int(c.skill_grant)})
	return out

# 兼容入口：老调用点（_ready / 变身）都走统一组装
func _setup_skills() -> void:
	_rebuild_skill_book()

# 条件效果的行为对象（批 14-B）
func condition_runner() -> ConditionRunner:
	return _cond_runner

func skill_book() -> SkillBook:
	return _skill_book

# 技能点余额（SkillBook 通过 has_method 取，不直接认识 HeroProgress）
func skill_points_available() -> int:
	return 0 if hero_progress == null else hero_progress.skill_points

func spend_skill_points(n: int) -> bool:
	if hero_progress == null or n <= 0 or hero_progress.skill_points < n:
		return false
	hero_progress.skill_points -= n
	EventBus.skill_points_changed.emit(hero_progress.instance_id, hero_progress.skill_points)
	return true

# 释放某个槽位的技能。**输入层与自检都走这一个入口**（SelectionController 只做键位映射与转调）。
func cast_skill_slot(slot: int, aim: Dictionary = {}) -> Dictionary:
	if _skill_book == null:
		return {"ok": false, "reason": "no_skill", "slot": slot}
	var r := _skill_book.cast_slot(slot, aim)
	if bool(r.get("ok", false)):
		print("[Hero] %s 释放技能 %s（槽 %d，目标 %d 个，行为 %d 条）"
			% [name, String(r.get("skill", "?")), slot, int(r.get("written", 0)), (r.get("actions", []) as Array).size()])
	return r

# 学习 / 升级某个槽位的技能（技能栏点击走这里）
func learn_skill_slot(slot: int) -> Dictionary:
	if _skill_book == null:
		return {"ok": false, "reason": "no_skill", "slot": slot}
	return _skill_book.learn_or_upgrade(slot)

func _clear_skills() -> void:
	if _skill_book != null:
		_skill_book.clear_all()

# 是否被 SelectionController 选中（选中圈显隐由它决定）
func is_selected() -> bool:
	return selection_ring != null and selection_ring.visible

# ---------- 移动：单程直线，到达即停（与 enemy.gd 的移动语义对称）----------

# 右键下令的落点。SelectionController 会按圆形预排布，给每个选中单位各算一个点。
func move_to(target: Vector2) -> void:
	move_target = target
	_has_move_order = true
	# 新指令 = 重新计数 ✓（不然旧指令的「卡住次数」会带到新指令上 ✓）
	_stuck_time = 0.0
	_stuck_best = INF
	_stuck_tries = 0
	_stuck_side = 0.0
	if _nav_agent != null:
		# 【批 6.6 · 2026-10-24】**目标吸附（带上限）** ✓ —— 「漂移」的根治 ✓
		#   漂移原理 ✗：`_move_tick` 只在 `is_target_reachable()` 为真时走路径 ✓
		#     目标点若**不在导航网格上**（点在墙边 14px 内 / 地图外 / 单位身上 ✗）→ 永远 false ✗
		#     → 退回**直线** → `move_and_slide` 撞墙滑 = 用户看到的「漂移」✗
		#   ✅ 修法：把目标**吸附**到最近的导航点 ✓ → `is_target_reachable()` 变真 ✓ → 永远走真实路径 ✓
		#   ⚠️ **必须带距离上限** ✗ —— 第一次没加上限就翻车了 ✓：
		#     没有导航覆盖时 `map_get_closest_point` **不返回原值** ✗（返回一个很远/很怪的点 ✗）
		#     → 英雄朝错误点走 ✓ → 把 Z97（「没有导航必须逐字退回直线」的约定 ✓）打红 ✗
		#     → 有了上限（`NAV_SNAP_MAX`）后：没有网格时吸附点距离巨大 ✗ → 自动**不吸附** ✓ 老行为不变 ✓
		var nm := get_world_2d().navigation_map
		var snapped: Vector2 = NavigationServer2D.map_get_closest_point(nm, target)
		if snapped.distance_to(target) <= NAV_SNAP_MAX:
			_nav_agent.target_position = snapped
		else:
			_nav_agent.target_position = target   # 老行为（没有导航时是空转 ✓ 见 _move_tick 的安全边界 ✓）
		# 【批 6.8】**导航诊断** ✓ —— 每次下令 0.15 秒后打印一次 ✓
		#   为什么延迟 ✗：代理的路径要等导航服务器同步一拍 ✓ 立刻打全是空值 ✗
		#   用途 ✓：用户报告「右键点墙 → 卡住 1 秒 → 后退斜走」时 ✓ 看这几行就能定位 ✗
		get_tree().create_timer(0.15).timeout.connect(_debug_nav_state.bind(target), CONNECT_ONE_SHOT)

# 当前是否有移动指令（右键下令或指定攻击目标的走位）
func is_moving() -> bool:
	return _has_move_order

# ---------- 每帧优先级：战斗命令 > 移动命令 > 自动攻击 ----------

func _physics_process(delta: float) -> void:
	# 【变身计时必须在死亡早退**之前**】否则英雄一死变身就永远不会到期（实测会卡在变身形态）。
	# 变身是「身体」的属性，死亡期间身体仍在场上等复活 —— 两条时间线各走各的。
	_tick_transition(delta)          # 变身过渡闪光（表现层，放在死亡早退之前 → 尸体上也照常衰减 ✓）
	if not _transform.is_empty():
		_transform["remain"] = float(_transform.get("remain", 0.0)) - delta
		if float(_transform["remain"]) <= 0.0:
			end_transform()
	# 死亡中（REVIVING / WAITING）的身体：不移动、不攻击。
	# _apply_state 关掉的是「能不能被打到/感知到」，这里补的是**行为**那一半 —— 尸体不会走路。
	# ⚠️ 这个 guard 同时决定「存活秒数」的含义：**只有活着的时间才算**（尸体不累加）。
	if is_dead():
		velocity = Vector2.ZERO
		return

	# 存活秒数（第十二刀）：只在活着时累加；TIME_AFTER 类条件每秒检查一次。
	alive_time += delta
	# 光环（第十三刀）：持有者每帧调一次，内部按 0.25 秒限流；死了下一帧就会自己清场
	if _aura_emitter != null:
		_aura_emitter.tick(delta)
	# 技能（第十三刀 · 批 2）：冷却递减 + 持续效果到期清理
	if _skill_book != null:
		_skill_book.tick(delta)
	_cond_tick += delta
	if _cond_tick >= COND_CHECK_INTERVAL:
		_cond_tick = 0.0
		# prev 用「上次检查时的存活秒数」——检查每秒一次，窗口要覆盖整秒
		_check_conditions(EffectCondition.TriggerType.TIME_AFTER, _last_cond_time)
		_last_cond_time = alive_time

	_attack_cd -= delta

	# 1) 右键指定的攻击目标：这是**战斗命令，会接管移动** —— 走进 attack_range 停下再打
	if attack_target != null:
		if not is_instance_valid(attack_target):
			attack_target = null          # 目标死了 / 被移除 → 清空，回到自动索敌
		else:
			_approach_and_attack(attack_target)
			return

	# 2) 玩家下的移动命令：**纯移动，路上不自动攻击**。
	#    war3 的规矩：右键移动就是纯移动，想边走边打要用 A+攻击移动（那是下一刀）。
	if _has_move_order:
		_move_tick(delta)
		return

	# 3) 站定时才自动攻击范围内最近的敌人。
	#    **自动攻击是原地打，不是自动走过去打** —— 超出 attack_range 的敌人不追、不移动。
	velocity = Vector2.ZERO
	var auto_target := _nearest_enemy_in_range()
	if auto_target != null:
		_try_attack(auto_target)

# 右键指定攻击目标（SelectionController 调）
func attack_order(target) -> void:
	if target == null or not is_instance_valid(target):
		return
	attack_target = target
	_has_move_order = false   # 战斗命令接管移动，撤掉纯移动命令


# ---------- 卡住脱困（第十六刀批 6-B）----------
#
# 【为什么需要它】实测过：**路径是对的**（拐点正常推进 ✓ `is_target_reachable()` = true ✓），
#   但单位会在**转角处楔住** ✗ —— 位置一动不动、离目标恒为 171 ✓（t280–t400 的轨迹 ✓）。
#   这就是「**寻路 ≠ 会走路**」那一步 ✓。
#
# 【文档给的答案】HANDOFF A.2 里参照项目就是这一招：`unit.check_stuck()` ——
#   「**0.7 秒没能接近目标就 `finish_order()`**」（注释原话「不然会一直互相顶」✓）。
#   我们分**两级**（比直接放弃更有用 ✓）：
#     · 第 1 次卡住 → **侧移一步**（朝目标方向的垂线轻推 0.18 秒 ✓）→ 通常就蹭过拐角了 ✓
#     · 第 2 次卡住 → **放弃指令**（`_finish_move()` ✓ 与参照项目同款 ✓）—— 免得顶着一面墙走一整局 ✓
#
# 【判据用「离当前拐点」而不是「离最终目标」】✗——绕行时离最终目标**本来就会先变大** ✓
#   （先绕到墙那头再折回 ✓），拿它当判据会把**正常绕行**判成卡住 ✓。
const NAV_SNAP_MAX := 64.0      # 【批 6.6】目标吸附上限（像素 ✓）—— 超过就认为「没有可用导航」✓ 不吸附 ✓
const STUCK_AFTER := 0.7          # 多久没进展算卡住（秒 ✓ 与参照项目同值 ✓）
const STUCK_SIDE_TIME := 0.35     # 侧移持续多久（秒 ✓ 实测 0.18 秒蹭不过去 ✓ 加长到 0.35 ✓）
const STUCK_EPS := 2.0            # 「有进展」的判据：离拐点近了至少这么多像素 ✓

var _stuck_time := 0.0
var _stuck_best := INF
var _stuck_tries := 0
var _stuck_side := 0.0            # > 0 = 正在侧移（这一帧由脱困接管 ✓）
var _stuck_dir := Vector2.ZERO

# 放弃指令：**就地停下** —— 与 `_finish_move()` 的唯一区别就是**不瞬移** ✓
# 【为什么必须单独一个函数】`_finish_move()` 是「到达」用的 ✓（末尾把人吸附到目标点 ✓ 正常到达时无操作 ✓）；
#   放弃时复用它会**把单位传送过墙** ✗（实测踩过 ✓）
func _abort_move() -> void:
	velocity = Vector2.ZERO
	_has_move_order = false
	if _nav_agent != null:
		_nav_agent.target_position = global_position   # 免得代理还在往老目标推 ✓

# 返回 true = **这一帧由脱困逻辑接管**（调用方不要再走正常移动 ✓）
func _tick_stuck(delta: float, to_aim: Vector2) -> bool:
	if _stuck_side > 0.0:
		# 侧移中：朝垂线方向推 ✓（照样过 `move_and_slide` ✓ 撞墙也不会穿 ✓）
		_stuck_side -= delta
		velocity = _stuck_dir * _move_speed * 0.7
		move_and_slide()
		return true
	var d: float = to_aim.length()
	if d < _stuck_best - STUCK_EPS:
		_stuck_best = d            # 有进展 ✓
		_stuck_time = 0.0
		return false
	_stuck_time += delta
	if _stuck_time < STUCK_AFTER:
		return false
	_stuck_tries += 1
	_stuck_time = 0.0
	_stuck_best = INF
	if _stuck_tries >= 3:
		# ⚠️ **放弃时绝不能调 `_finish_move()`** ✗ —— 它最后一句是 `global_position = move_target` ✓：
		#   正常到达时那是**无操作** ✓（人已经在目标点了 ✓），但「放弃」时等于**穿墙瞬移** ✗✗
		#   （实测：Z96b 一度显示「到达=true 最近距离=0」✓ 其实是放弃时传送过去的 ✓ 不是走过去的 ✓）
		print("[Hero] 连续卡住两次 → 放弃移动指令（就地停下 ✓ 不瞬移 ✓）")
		_abort_move()
		return true
	_stuck_side = STUCK_SIDE_TIME
	_stuck_dir = to_aim.normalized().orthogonal()
	# 挑**朝目标那一侧**绕 ✓（垂线有两个方向 ✓ 选错会绕远 ✓）
	if _stuck_dir.dot(move_target - global_position) < 0.0:
		_stuck_dir = -_stuck_dir
	# 第 2 次起**换另一侧** ✓（同侧反复蹭不出去说明那一侧被挡死了 ✓）
	if _stuck_tries % 2 == 0:
		_stuck_dir = -_stuck_dir
	# 【批 6.9】**卡住现场** ✓ —— 只有第一次打 ✓ 免得刷屏 ✗
	if _stuck_tries == 1:
		var aim_dbg := move_target
		if _nav_agent != null and not _nav_agent.is_navigation_finished():
			aim_dbg = _nav_agent.get_next_path_position()
		# 【批 6.10】**撞到了什么** ✓ —— 决定「是墙 ✓ 还是塔/兵（不在导航网格里）✗」
		var hit_desc := ""
		for i in range(get_slide_collision_count()):
			var col := get_slide_collision(i)
			var other = col.get_collider()
			var nm2 := "<null>"
			var grp2 := ""
			if other != null:
				nm2 = String(other.name)
				for gname in ["building", "soldiers", "heroes", "enemies"]:
					if other.is_in_group(gname):
						grp2 += ("[" + gname + "]")
			var nrm: Vector2 = col.get_normal()
			hit_desc += "\n    → " + nm2 + grp2 + " 法线=" + str(nrm)
		print("[StuckDebug] 撞击数=", get_slide_collision_count(), hit_desc)
		print("[StuckDebug] 位置=", global_position, " 目标=", move_target,
			" 下一个拐点=", aim_dbg,
			" 速度=", velocity,
			" 可达=", (_nav_agent.is_target_reachable() if _nav_agent != null else false),
			" 路径点数=", (_nav_agent.get_current_navigation_path().size() if _nav_agent != null else 0))
	print("[Hero] 卡住 0.7 秒 → 侧移蹭拐角（第 ", _stuck_tries, " 次）")
	return true

func _move_tick(delta: float) -> void:
	var to_target := move_target - global_position
	if to_target.length() <= arrive_radius:
		_finish_move()
		return

	# 【寻路】（第十六刀批 6）有导航就朝**下一个拐点**走 ✓；
	#   ⚠️ 安全边界：没有导航区域时 `get_next_path_position()` 返回的就是目标点本身 ✓
	#   → 逐字退回「直线 + 撞墙滑」✓ **老行为不变** ✓（自检 Z97 钉这一条 ✓）
	var aim := move_target
	if _nav_agent != null and not _nav_agent.is_navigation_finished():
		var p := _nav_agent.get_next_path_position()
		# ⚠️ **判据只认 `is_target_reachable()`** ✗ —— 两条错路都实测踩过：
		#   ① 「拐点不会比目标更远」✗ → 绕行的**第一个拐点天然可以更远** ✓（先绕到墙那头再折回 ✓）
		#      → 把合法绕行也拒了 → 退回直线 → 卡在墙前 ✓（Z96b 抓到的 ✓）
		#   ② 「路径数组非空」✗ → **没有导航覆盖时它也是非空的** ✓（Godot 会返回一条含 `(0, 0)` 的路径 ✓）
		#      → 采信后单位**朝世界原点走** ✓（离目标 120 → 200 ✓ Z97 抓到的 ✓）
		#   ✅ 正解：`is_target_reachable()` —— **只有目标真的落在导航网格上才为真** ✓
		if _nav_agent.is_target_reachable() and p.is_finite() and p.distance_to(global_position) > 0.5:
			aim = p
	var to_aim := aim - global_position
	if _tick_stuck(delta, to_aim):
		return                     # 这一帧交给脱困逻辑 ✓
	if to_aim.length() > 1.0:
		velocity = to_aim.normalized() * _move_speed
	else:
		velocity = to_target.normalized() * _move_speed
	move_and_slide()

	# 移动后复检：够近，或这一帧跨过了目标点（前后向量点积 <= 0），都算到达
	var after := move_target - global_position
	var crossed: bool = after.dot(to_target) <= 0.0
	# ⚠️ 「跨过目标点」这条**只对直线成立** ✗ —— 绕行时中途越过目标的垂线是**正常**的 ✓，
	#   照着判会「半路判定到达」→ 停下不动 ✓（实测：绕行到位前卡在离目标 172 处 ✓ Z96b 抓到的 ✓）
	#   → 有**真实路径**时，到达与否交给「距离」与代理自己判 ✓
	if _nav_agent != null and _nav_agent.is_target_reachable():
		crossed = false
	if after.length() <= arrive_radius or crossed or (_nav_agent != null and _nav_agent.is_target_reached()):
		_finish_move()

# 走向指定目标；进了 attack_range 就停下打。目标跑开就跟上去，始终保持在攻击距离内。
func _approach_and_attack(target) -> void:
	var to_target: Vector2 = (target as Node2D).global_position - global_position
	if to_target.length() > attack_range:
		velocity = to_target.normalized() * _move_speed
		move_and_slide()
		return
	velocity = Vector2.ZERO
	_try_attack(target)

# 自动索敌：只找**当前就在 attack_range 内**的最近敌人（不移动、不追出范围）
func _nearest_enemy_in_range() -> Node:
	var best: Node = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(GROUP_ENEMIES):
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		var d: float = global_position.distance_to((n as Node2D).global_position)
		if d <= attack_range and d < best_d:
			best_d = d
			best = n
	return best

func _try_attack(target) -> void:
	if _attack_cd > 0.0 or not is_instance_valid(target):
		return
	if not target.has_method("take_damage"):
		return
	_attack_cd = _attack_interval
	var dv = target.get("defense")
	var target_defense: float = 0.0 if dv == null else float(dv)
	# 【第七刀】不再传 attacker：经验改由 GameManager 订阅 enemy_died 后按**范围**分发，
	# 击杀归属（last_hit）机制已删除。没有消费者就不留死参数。
	# 【伤害结算层】走统一入口 ✓（穿透 / 倍率 / 暴击 / 反伤都在里面 ✓ 这里不再自己算公式 ✓）
	DamagePipeline.strike(self, target, attack_power, target_defense, false)
	_show_attack(target)

func _show_attack(target) -> void:
	if attack_line != null and target is Node2D:
		attack_line.flash_to((target as Node2D).global_position)
	Combat.flash_hit(target)

# 占位贴图：把 icon 缩到 DEBUG_SPRITE_SIZE 见方再挂上。
# **占位用，不属于战斗逻辑** —— 真正的外观走 model_scene。
static func make_placeholder_sprite(tex: Texture2D) -> Sprite2D:
	var spr := Sprite2D.new()
	spr.name = "DebugIconPlaceholder"
	spr.texture = tex
	var w := float(tex.get_width())
	if w > 0.0:
		var s := DEBUG_SPRITE_SIZE / w
		spr.scale = Vector2(s, s)
	return spr

# ---------- 受击与死亡 ----------

# 受击。血量归零 → 死（**第八刀起不再是「下限 1」**）。
# 已经死了的身体不吃伤害 —— 与 enemy.gd 的 _dead 同构，兜住同一帧被多个来源打空的情况。
# 【伤害结算层】`source` = 伤害来源（反伤要用它打回去 ✓ 不填也不报错 ✓ 兼容旧调用 ✓）

# 【暴击飘字】（第十六刀收尾批 ✓ 批 1 留的边界）暴击 = 橙红 + 更大 ✓ 非暴击沿用原样 ✓
#   ⚠️ 表现层 ✓：只决定飘字长什么样 ✗ **不参与任何结算** ✓
func _spawn_damage_number(amount: float, is_crit: bool) -> void:
	if is_crit:
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(1.0, 0.42, 0.15), 1.35)
	else:
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount)

func take_damage(amount: float, source = null, is_crit: bool = false) -> void:
	if is_dead():
		return
	var prev_ratio := hp_ratio()
	current_hp -= amount
	_spawn_damage_number(amount, is_crit)   # 伤害数字（批次 D 表现层；只读，不参与结算）
	if current_hp <= 0.0:
		die()
		return
	# 条件效果（第十二刀）：HP_BELOW 类条件在**血量真正变化的地方**检查，事件驱动、零每帧开销。
	# 没配条件的英雄在这里只有一次 `is_empty()` 判断（_check_conditions 自己提前返回）。
	_check_conditions(EffectCondition.TriggerType.HP_BELOW, prev_ratio)

# 【治疗】与 `take_damage` **对称** ✓（牧师用 ✓ 夹血上限 ✓ 绿字 ✓ 不走死亡判定 ✓）
func heal(amount: float, source = null) -> void:
	if is_dead() or amount <= 0.0:
		return
	var mx: float = stats.get_final(StatBlock.StatType.MAX_HP)
	current_hp = minf(current_hp + amount, mx)
	DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(0.55, 1.0, 0.62))

# 是否处于死亡状态（REVIVING / WAITING）。
# **enemy.gd 就是靠它跳过尸体的** —— _nearest_in_group / _valid_locked 都写了
# has_method("is_dead") 检查。所以「怪不追尸体」不需要英雄退组，两者解耦。
func is_dead() -> bool:
	return hero_progress != null and hero_progress.state != HeroProgress.HeroState.ALIVE

# 死亡。判定顺序（有存活基地 → REVIVING / 5 秒；否则查复活技能道具 → 否则 WAITING）
# **全部在 HeroStateTracker.on_hero_died() 里**，英雄只负责上报，不复制那份 if-else ——
# DESIGN 第五章 §2 只有一处实现，两个地方各写一遍迟早走样。
#
# 【为什么不 queue_free】进度是「灵魂」（HeroProgress），身体可换：
#   · 状态字段在灵魂上，所以 hero_states 的登记关系不会因为身体消失而丢，
#     「全员 WAITING」才有得数（_tracked 里存的是 HeroProgress，不是节点）
#   · 复活只需把状态改回 ALIVE，身体原地回到场上（_apply_state 负责还原可见/碰撞/组）
# 广播顺序：**先让状态机落定，再广播 hero_died()** —— 订阅者拿到信号时 is_dead() 已经是 true。
func die() -> void:
	if is_dead():
		return
	current_hp = 0.0
	_clear_auras()    # 死亡立刻撤光环（身体还在场上等复活，但光环不该继续生效）
	_clear_skills()   # 技能同理
	if GameManager.hero_states != null:
		GameManager.hero_states.on_hero_died(hero_progress)
	EventBus.hero_died.emit()

# 到达移动目标点：清掉移动指令。**不做自动攻击衔接** —— 到位后由 _physics_process
# 下一帧走「站定自动攻击」分支（原地打，不追）。
# 【批 4 · 2026-10-24 用户】回合结束 → **原地复原** ✓（用户：「死亡的单位回合结束刷新 ✓」）
#   ⚠️ 不是「等待救援复活」✗ —— 只由**回合结束**触发 ✓（或原地复活类技能/天赋 ✓ 另算）
func revive_in_place() -> void:
	if hero_progress == null:
		return
	hero_progress.state = HeroProgress.HeroState.ALIVE
	recalculate_stats()   # 血上限重算（装备/天赋可能变过 ✓）
	var mx: float = stats.get_final(StatBlock.StatType.MAX_HP)
	current_hp = mx
	visible = true
	set_physics_process(true)
	set_process(true)
	EventBus.hero_state_changed.emit(hero_progress.instance_id, HeroProgress.HeroState.ALIVE)
	print("【回合复原】英雄 ", name, " 原地复活 ✓ hp=", current_hp)

# 【批 6.8】导航诊断 ✓（只打日志 ✗ 不影响行为 ✗）
func _debug_nav_state(target: Vector2) -> void:
	if _nav_agent == null:
		print("[NavDebug] 没有 NavigationAgent2D ✗")
		return
	var path := _nav_agent.get_current_navigation_path()
	print("[NavDebug] 英雄位置=", global_position, "  点选目标=", target,"  代理目标=", _nav_agent.target_position,
		"  可达=", _nav_agent.is_target_reachable(),
		"  路径点数=", path.size(),
		"  已寻路完=", _nav_agent.is_navigation_finished(),
		"  卡住次数=", _stuck_tries)
	if path.size() >= 2:
		print("[NavDebug]   前 3 个拐点=", path.slice(0, 3))

func _finish_move() -> void:
	global_position = move_target
	velocity = Vector2.ZERO
	_has_move_order = false
