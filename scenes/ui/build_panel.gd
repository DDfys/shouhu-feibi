# scenes/ui/build_panel.gd
# 建造与生产面板：**只在选中基地时显示**，屏幕右下角（层 6）。
#   · 上半区「塔（放置型）」：点按钮进放置模式，左键放下（第九刀）
#   · 下半区「兵（生产型）」：点按钮**入生产队列**（第十一刀），队列一只一只出厂，出厂后走向集结点
#
# 【只展示 + 收输入】能不能建 / 钱够不够 / 位置能不能放 / 队列满没满，**全部问实体**（BuildManager / Base）——
#   UI 不碰核心逻辑（ARCHITECTURE 第三章：抽卡概率判定、占格计算这类都不放在 UI 里）。
#   判定的**唯一入口**：塔 → BuildManager.start_place()；兵 → Base.try_enqueue_soldier()。
# 【数据源】订阅 EventBus：selection_changed（换选中）/ player_base_destroyed（游侠模式）/
#   gold_changed（余额）/ build_mode_changed（放置模式开关）/ soldier_queued + soldier_spawned（生产）。
#   ⚠️ 但刷新时**直接读一次实体**（can_build / gold / 队列），不缓存镜像 ——
#   缓存过一次 can_build，第九刀自检里「先进入游侠模式、再恢复」就把面板卡在隐藏状态了；
#   信号只负责「什么时候刷」，值一律现读。
extends CanvasLayer

# CanvasLayer 层号：5 属性面板 / **6 建造面板** / 10 HUD / 20 天赋弹窗 / 30 胜负遮罩。
# 同层会按节点顺序乱叠，所以用没用过的 6（ARCHITECTURE 第十五章）。
const LAYER := 6
const SKILL_BAR_SCENE := "res://scenes/ui/skill_bar.tscn"

# 【U2：右下角指令区（war3 式）】本面板从「建造面板」升级成**右下角指令区**：
#   · 顶部两个页签：建造 / 技能（war3 的命令面板就是「主命令 + 子菜单」的切换）；
#   · 建造页 = 原来的塔/兵网格 + 生产队列（**节点名一律不动**：自检 V20 走 Panel/Box/TowerGrid、
#     Panel/Box/SoldierGrid、Panel/Box/QueueLabel，还有按钮 Panel/Box/SoldierGrid/Produce_test_soldier）；
#   · 技能页 = 把 `skill_bar.tscn` **整条并入**（调 `take_content()` 把它的格子行摘过来放进 SkillHost ✓
#     不重写技能栏 —— 它的按键 / 学习 / 冷却 / 被动格逻辑一行没动 ✓）；
#   · 显示规则**保持原样**：只在选中基地时显示（自检 T9 钉着这条）✓
var _page := 0
var _tab_build: Button = null
var _tab_skill: Button = null
var _skill_host: VBoxContainer = null
var _tabs_row: Control = null
var _overlays_open: Dictionary = {}   # 【U9】大界面开着时本面板折叠 ✓
var _selected_tower = null             # 选中的塔（有升级/拆除能力 ✓ 第十六刀批 3）
const TipScript := preload("res://scenes/ui/info_tip.gd")   # 浮窗脚本（不用全局类 ✓ 见 info_tip.gd 头注释）
var tip: PanelContainer = null          # 建造单位详情浮窗（悬停建造/生产按钮 ✓ 用户要求）
var _skill_bar = null
var _build_nodes: Array = []
# 【U2-改】按钮不再按「塔 / 兵」分流 ✗ —— 按产物自己的 `production_mode` 分流（PLACE / QUEUE）✓
# 基地 / 英雄的白板也在这个目录，它们两个类型都不是，自动被排除。
const UNIT_DIR := "res://data/units/"

@onready var panel: Control = get_node_or_null("Panel")
@onready var tower_grid: GridContainer = get_node_or_null("Panel/Box/TowerGrid")
@onready var soldier_grid: GridContainer = get_node_or_null("Panel/Box/SoldierGrid")
@onready var queue_label: Label = get_node_or_null("Panel/Box/QueueLabel")
@onready var queue_bar: ProgressBar = get_node_or_null("Panel/Box/QueueBar")
@onready var hint_label: Label = get_node_or_null("Panel/Box/Hint")

var _selected: Array = []
# 【U2-改】四本表都按 `UnitData` 存（不再按塔/兵类型 ✗）：分组只看产物的 production_mode ✓
var _tower_datas: Dictionary = {}      # id -> UnitData（放置型）
var _tower_buttons: Dictionary = {}    # id -> Button
var _soldier_datas: Dictionary = {}    # id -> UnitData（入队型）
var _soldier_buttons: Dictionary = {}  # id -> Button
var _builder = null                    # 当前选中的「建造者」单位（谁的 builds 非空）

func _ready() -> void:
	layer = LAYER
	EventBus.selection_changed.connect(_on_selection_changed)
	EventBus.gold_changed.connect(_on_refresh_signal)
	EventBus.player_base_destroyed.connect(_on_base_destroyed)
	EventBus.build_mode_changed.connect(_on_build_mode_changed)
	# 生产：队列变了 / 兵出厂了 → 重刷一次（值仍然现读实体，信号只负责「什么时候刷」）
	EventBus.soldier_queued.connect(_on_production_signal)
	EventBus.soldier_spawned.connect(_on_production_signal)
	# 指令区底图接口（`UITheme.COMMAND_PANEL_TEXTURE` ✓ 留空 → 纯色底 ✓）
	if panel is PanelContainer:
		UITheme.apply_panel_bg(panel, UITheme.COMMAND_PANEL_TEXTURE)
	_register_layout_panel.call_deferred()
	_register_hotkeys()          # 【批 3】建造快捷键（1–9 / U / Delete ✓ 代码注册 ✓ 与项目其它输入一致 ✓）
	EventBus.ui_overlay_state_changed.connect(_on_overlay_state_changed)
	_rebuild_commands()      # 无选中 → 空命令卡（war3 里没选中时命令卡就是空的）✓
	_setup_commander()
	# 【U4】面板**常驻**：不再 `visible = false`（未选中时只留背景、内容收起 ✓ 见 _refresh）
	# 初始化顺序：本面板可能比 SelectionController / GameManager 数据更早或更晚 ready，
	# 先等一帧再强制刷一次（hero_stats_panel 同一个处理）。
	await get_tree().process_frame
	_refresh()

# 生产进度条**只在面板可见时**每帧刷（不可见 = 零开销，面板本来就是偶尔看一眼的东西）。
func _process(_delta: float) -> void:
	if panel != null and panel.visible:
		_refresh_queue()

# ---------- 塔 / 兵清单（数据驱动，照 CardPool 扫 data/cards 的做法扫 data/units）----------

# ---------- 指令区：页签 + 技能栏并入（U2）----------

func _setup_commander() -> void:
	_tab_build = get_node_or_null("Panel/Box/Tabs/TabBuild")
	_tab_skill = get_node_or_null("Panel/Box/Tabs/TabSkill")
	_skill_host = get_node_or_null("Panel/Box/SkillHost")
	_tabs_row = get_node_or_null("Panel/Box/Tabs")
	for p in ["Panel/Box/Title", "Panel/Box/TowerTitle", "Panel/Box/TowerGrid", "Panel/Box/SoldierTitle",
			"Panel/Box/SoldierGrid", "Panel/Box/QueueLabel", "Panel/Box/QueueBar", "Panel/Box/Hint"]:
		var n := get_node_or_null(p)
		if n != null:
			_build_nodes.append(n)
	if _tab_build != null:
		_tab_build.pressed.connect(set_page.bind(0))
	if _tab_skill != null:
		_tab_skill.pressed.connect(set_page.bind(1))
	# 技能栏整条并入：先入树（它的 _ready 会把格子建好），再把内容摘进 SkillHost ✓
	if _skill_host != null and ResourceLoader.exists(SKILL_BAR_SCENE):
		var bar = (load(SKILL_BAR_SCENE) as PackedScene).instantiate()
		add_child(bar)
		for n in bar.take_content():
			_skill_host.add_child(n)
		_skill_bar = bar
	set_page(0)

# 切页：建造页显示原来的建造内容，技能页显示并入的技能栏（当前页的页签置灰作视觉反馈）
func set_page(p: int) -> void:
	_page = clampi(p, 0, 1)
	if _tabs_row != null and _selected.size() > 0:
		_tabs_row.visible = true
	for n in _build_nodes:
		if is_instance_valid(n):
			(n as CanvasItem).visible = (_page == 0)
	if _skill_host != null:
		_skill_host.visible = (_page == 1)
	if _tab_build != null:
		_tab_build.disabled = (_page == 0)
	if _tab_skill != null:
		_tab_skill.disabled = (_page == 1)

func current_page() -> int:
	return _page

func skill_bar():
	return _skill_bar

# 【U2-改：命令卡由**选中单位的能力**决定（war3 式）】**不再扫目录、也不再判 `is Base`** ✗
#   选中里的单位谁的 `unit_data().builds` 非空，谁就是「建造者」；按钮就按那份清单出 ✓
#   于是：基地能造、工程师兵也能造、敌方的兵营也能造 —— 全看数据 ✓ 任意组装 ✓
func _rebuild_commands() -> void:
	if tower_grid == null or soldier_grid == null:
		push_warning("[BuildPanel] 找不到 TowerGrid / SoldierGrid")
		return
	# 【必须立刻 remove_child 再 queue_free】只 queue_free 是**延迟**的 → 旧按钮这一帧还挂在树上，
	#   `get_node_or_null("Panel/Box/TowerGrid/Build_xxx")` 会拿到**待删的那个**（新按钮被自动改名）✗
	#   —— 自检 T14 就是这么红的（它按名字取按钮，读到了旧按钮的 enabled 状态）✓
	for c in tower_grid.get_children():
		tower_grid.remove_child(c)
		c.queue_free()
	for c in soldier_grid.get_children():
		soldier_grid.remove_child(c)
		c.queue_free()
	_tower_datas.clear()
	_tower_buttons.clear()
	_soldier_datas.clear()
	_soldier_buttons.clear()
	_builder = null
	var builds: Array[UnitData] = []
	for u in _selected:
		if not is_instance_valid(u) or not u.has_method("unit_data"):
			continue
		var d: UnitData = u.unit_data()
		if d != null and not d.builds.is_empty():
			_builder = u
			builds = d.builds
			break
	for entry in builds:
		if entry == null:
			continue
		# 【按产物自己的 production_mode 分组】PLACE = 放置型建筑；QUEUE = 入队生产 ✓
		# ⚠️ 两个容器的**节点名**是历史包袱（TowerGrid / SoldierGrid），自检 V20 按名字取 ✗ 不能改；
		#   但语义已经是「放置型 / 入队型」而不是「塔 / 兵」✓
		if entry.production_mode == UnitData.ProductionMode.PLACE:
			_add_place_button(entry)
		else:
			_add_queue_button(entry)
	# 【塔的指令】（第十六刀批 3）：**能力判定** ✓ 只要它实现了升级/拆除就显示 ✓ 不判类型 ✓
	_selected_tower = null
	if _builder == null and _selected.size() == 1:
		var t = _selected[0]
		if is_instance_valid(t) and t.has_method("can_upgrade") and t.has_method("sell"):
			_selected_tower = t
	if _selected_tower != null:
		_add_tower_command_buttons()
	if _builder != null:
		print("[BuildPanel] %s 的命令：放置 %d 种 %s；生产 %d 种 %s"
			% [_builder.name, _tower_datas.size(), _tower_datas.keys(), _soldier_datas.size(), _soldier_datas.keys()])
	elif _selected_tower != null:
		print("[BuildPanel] 塔命令：可升级=", _selected_tower.can_upgrade(), " 升级价=", _selected_tower.upgrade_cost(), " 退款=", _selected_tower.sell_refund())

# 塔的两个命令：升级（U ✓ 显示价格、钱不够置灰 ✓）/ 拆除（Delete ✓ 显示退款 ✓）
func _add_tower_command_buttons() -> void:
	var d: UnitData = _selected_tower.unit_data()
	var can_up: bool = _selected_tower.can_upgrade()
	var cost: int = _selected_tower.upgrade_cost() if can_up else 0
	var up := Button.new()
	up.name = "CmdUpgrade"
	up.text = ("升级（U）\n%d" % cost) if can_up else "已满级"
	up.tooltip_text = "快捷键 U：升级为更强的塔（换白板 ✓ 属性重算 ✓）"
	up.custom_minimum_size = Vector2(120.0, 56.0)
	up.disabled = not can_up or (cost > 0 and GameManager.gold < cost)
	up.pressed.connect(_on_upgrade_pressed)
	tower_grid.add_child(up)
	_tower_buttons["__upgrade"] = up
	var refund: int = _selected_tower.sell_refund()
	var sell := Button.new()
	sell.name = "CmdSell"
	sell.text = "拆除（Del）\n+%d" % refund
	sell.tooltip_text = "快捷键 Delete：拆掉这座塔，退回 %d 金币（比例写在白板 sell_ratio 上 ✓）" % refund
	sell.custom_minimum_size = Vector2(120.0, 56.0)
	sell.pressed.connect(_on_sell_pressed)
	tower_grid.add_child(sell)
	_tower_buttons["__sell"] = sell

func _on_upgrade_pressed() -> void:
	if _selected_tower != null and is_instance_valid(_selected_tower):
		_selected_tower.upgrade()
		_refresh()

func _on_sell_pressed() -> void:
	if _selected_tower != null and is_instance_valid(_selected_tower):
		_selected_tower.sell()

func _add_place_button(d: UnitData) -> void:
	var b := Button.new()
	b.name = "Build_" + d.id
	# 名字在上、费用在下一行（老项目「基地：建造与生产」的按钮就是这个排版）
	b.text = "%s\n%d" % [d.unit_name, d.build_cost]
	b.custom_minimum_size = Vector2(120.0, 56.0)
	b.pressed.connect(_on_build_pressed.bind(d))
	# 【U5·用户要求】建造按钮悬停 → 显示**建造单位的详情（数值和技能）** ✓
	b.mouse_entered.connect(_on_build_hover.bind(d, b))
	b.mouse_exited.connect(_on_build_unhover)
	tower_grid.add_child(b)
	_tower_datas[d.id] = d
	_tower_buttons[d.id] = b

func _add_queue_button(d: UnitData) -> void:
	var b := Button.new()
	b.name = "Produce_" + d.id
	# 与放置按钮同排版（名字 + 费用）
	b.text = "%s\n%d" % [d.unit_name, d.build_cost]
	b.custom_minimum_size = Vector2(120.0, 56.0)
	b.pressed.connect(_on_produce_pressed.bind(d))
	b.mouse_entered.connect(_on_build_hover.bind(d, b))   # 生产按钮同理 ✓
	b.mouse_exited.connect(_on_build_unhover)
	soldier_grid.add_child(b)
	_soldier_datas[d.id] = d
	_soldier_buttons[d.id] = b

# ---------- 大界面折叠（U9 用户拍板）----------
func _on_overlay_state_changed(kind: String, open: bool) -> void:
	if open:
		_overlays_open[kind] = true
	else:
		_overlays_open.erase(kind)
	_refresh()

# ---------- UI 编辑模式（U7 方案 C）----------
func _register_layout_panel() -> void:
	var ui = get_tree().get_first_node_in_group("ui_layout")
	if ui != null and panel != null:
		ui.register("command_panel", panel, "技能 / 指令区")

# ---------- 建造快捷键（第十六刀批 3）----------
#
# 设计：**按位置编号**（1–9 = 指令卡里第 1..9 颗按钮 ✓）—— 与 war3「每颗按钮自带一个热键」等价但更统一：
#   玩家不用记每个兵/塔各是哪个字母 ✓ 代价是换页时编号会变 ✓（当前指令卡最多 4 颗 ✓ 够用 ✓）
# 额外两颗固定键：U = 升级、Delete = 拆除（war3 惯例 ✓ 与位置编号不冲突 ✓）
const HOTKEY_SLOTS := 9
const ACTION_SLOT := "cmd_slot_"
const ACTION_UPGRADE := "cmd_upgrade"
const ACTION_SELL := "cmd_sell"

func _register_hotkeys() -> void:
	for i in range(1, HOTKEY_SLOTS + 1):
		var a := ACTION_SLOT + str(i)
		if not InputMap.has_action(a):
			InputMap.add_action(a)
			var ev := InputEventKey.new()
			ev.physical_keycode = KEY_1 + (i - 1)   # KEY_1..KEY_9 是连号 ✓
			InputMap.action_add_event(a, ev)
	for pair in [[ACTION_UPGRADE, KEY_U], [ACTION_SELL, KEY_DELETE]]:
		var act := String(pair[0])
		if not InputMap.has_action(act):
			InputMap.add_action(act)
			var ev2 := InputEventKey.new()
			ev2.physical_keycode = int(pair[1])
			InputMap.action_add_event(act, ev2)

# 指令卡里**当前可见**的按钮（按格子顺序 ✓ 与界面上的 1..9 一一对应 ✓）
func card_buttons() -> Array:
	var out: Array = []
	if _page == 0:
		for g in [tower_grid, soldier_grid]:
			if g == null:
				continue
			for c in g.get_children():
				if c is Button and (c as Button).visible:
					var b := c as Button
					if b.name == "CmdUpgrade" or b.name == "CmdSell":
						continue      # 这两颗走 U / Delete ✓ 不占编号 ✓
					out.append(b)
	return out

func _unhandled_input(event: InputEvent) -> void:
	if panel == null or not panel.visible or _overlays_open.size() > 0:
		return
	for i in range(1, HOTKEY_SLOTS + 1):
		if event.is_action_pressed(ACTION_SLOT + str(i)):
			var btns := card_buttons()
			if i <= btns.size() and not (btns[i - 1] as Button).disabled:
				(btns[i - 1] as Button).pressed.emit()
				get_viewport().set_input_as_handled()
			return
	if event.is_action_pressed(ACTION_UPGRADE) and _selected_tower != null:
		get_viewport().set_input_as_handled()
		var up := tower_grid.get_node_or_null("CmdUpgrade") as Button if tower_grid != null else null
		if up != null and not up.disabled:
			up.pressed.emit()
		return
	if event.is_action_pressed(ACTION_SELL) and _selected_tower != null:
		get_viewport().set_input_as_handled()
		var sl := tower_grid.get_node_or_null("CmdSell") as Button if tower_grid != null else null
		if sl != null:
			sl.pressed.emit()

# ---------- 悬停详情（U5）----------

func _on_build_hover(d: UnitData, btn: Button) -> void:
	if d == null:
		return
	if tip == null:
		tip = TipScript.new()
		tip.name = "BuildTip"
		tip.z_index = 100        # 盖在指令区面板上面 ✓（浮窗往左上方摆，不会被屏幕切掉 ✓）
		add_child(tip)
	tip.fill(d.id, TipScript.unit_title(d), TipScript.unit_body(d))
	tip.show_at(btn)

func _on_build_unhover() -> void:
	if tip != null:
		tip.hide_tip()

# ---------- 输入 ----------

# 点塔按钮：进放置模式；**再点一次同一颗 = 取消**（右键 / Esc 也能取消，见 SelectionController）。
func _on_build_pressed(d: UnitData) -> void:
	var bm: BuildManager = GameManager.build_manager
	if bm == null:
		return
	if bm.is_placing() and bm.placing() == d:
		bm.cancel_place()
	else:
		bm.start_place(d)   # 钱不够 / 游侠模式 → 内部直接拒，这里不用再判一次
	_refresh()

# 点兵按钮：入生产队列。**判定全在 Base.try_enqueue_soldier()**（队列上限 / 钱 / 游侠模式），
# 这里只负责调它 + 刷显示 —— UI 里不写第二份 if。
func _on_produce_pressed(d: UnitData) -> void:
	# 【U2-改】不再找「基地」✗ —— 谁有能力造，谁就是 _builder（war3 里农夫/兵营都能生产）✓
	if _builder == null or not is_instance_valid(_builder):
		return
	if not _builder.has_method("try_enqueue_soldier"):
		return                          # 这个建造者没有生产队列能力（比如只会放建筑的）→ 点不动 ✓
	_builder.try_enqueue_soldier(d)
	_refresh()

# ---------- 信号 ----------

func _on_selection_changed(units: Array) -> void:
	_selected = units
	_rebuild_commands()    # 命令卡**跟着选中对象重建**（war3 规则：选中谁，卡里就是谁的指令）✓
	_sync_selection()      # **只在选中变化时**决定默认页 —— 不然玩家手动切页会被别的刷新（金币/生产）弹回去 ✗
	_refresh()

# 按选中对象决定「默认页」：有可建造的基地 → 建造页；否则（英雄 / 塔 / 兵 / 无选中）→ 技能页 ✓
func _sync_selection() -> void:
	if _skill_host == null:
		return
	var p: PlayerData = GameManager.get_local_player()
	var can_build: bool = p != null and p.can_build()
	# 「能不能建造」= **选中单位有能力造**（builds 非空）且 该玩家还能建（没进游侠模式）✓ —— 与类型无关 ✓
	var builder: bool = _builder != null and can_build
	if _tab_build != null:
		_tab_build.visible = builder
	set_page(0 if builder else 1)

func _on_refresh_signal(_arg = null) -> void:
	_refresh()

func _on_base_destroyed(_peer_id: int) -> void:
	_refresh()

func _on_build_mode_changed(_build_id: String) -> void:
	_refresh()

# soldier_queued(soldier_data) / soldier_spawned(soldier) 两个信号参数个数不同 —— 用带默认值的形式一起收
func _on_production_signal(_a = null, _b = null) -> void:
	_refresh()

# ---------- 刷新（只展示）----------

# 显示条件（**war3 规则，用户拍板**）：面板**跟着选中对象走** ——
#   · 没有选中任何单位 → 隐藏（war3 里没选中时命令栏是空的）；
#   · 选中基地 → 显示，且默认落在**建造页**（只有基地能建造）；
#   · 选中英雄 / 塔 / 兵 → 显示，且落在**技能页**（技能栏自己跟着 selection_changed 换成该单位的技能）；
#   · 基地进了游侠模式（can_build=false）→ 建造页不可用，退到技能页，但**面板不消失**（单位还选着呢）。
# 页签可用性在 `_sync_selection()` 里定：**建造页只对基地开放** ✓
func _refresh() -> void:
	if panel == null:
		return
	var p: PlayerData = GameManager.get_local_player()
	var can_build: bool = p != null and p.can_build()
	var gold: int = 0 if p == null else p.gold
	# 【U4·用户拍板】指令区**常驻**：面板一直显示 ✓；没有选中单位时**只留背景、不显示内容** ✓
	# 【U9】天赋页 / 抽卡 5 选 1 开着时**折叠**本面板 ✓（关闭后自动恢复 ✓）
	panel.visible = _overlays_open.is_empty()
	var has_sel: bool = _selected.size() > 0
	if _tabs_row != null:
		_tabs_row.visible = has_sel
	if _tab_build != null:
		_tab_build.visible = has_sel and _builder != null and can_build
	if not has_sel:
		# 未选中：把内容全部收起（技能格、建造网格、队列…），背景面板照常显示 ✓
		if _skill_host != null:
			_skill_host.visible = false
		for n in _build_nodes:
			if is_instance_valid(n):
				(n as CanvasItem).visible = false
		return

	var bm: BuildManager = GameManager.build_manager
	var placing_id := ""
	if bm != null and bm.is_placing():
		placing_id = bm.placing().id
	for id in _tower_datas.keys():
		var d: UnitData = _tower_datas[id]
		var b: Button = _tower_buttons[id]
		b.disabled = gold < d.build_cost          # 钱不够 → 点不动（不是点了才报错）
		b.modulate = Color(0.65, 1.0, 0.65) if id == placing_id else Color.WHITE

	# 【U2-改】队列满不满，问「建造者」自己（谁有能力造就问谁）✓ 不再引用基地类型 ✗
	var queue_full: bool = _builder != null and _builder.has_method("queue_size") and _builder.queue_size() >= _builder.queue_capacity()
	for id in _soldier_datas.keys():
		var sd: UnitData = _soldier_datas[id]
		var sb: Button = _soldier_buttons[id]
		# 钱不够 / 队列满 → 点不动。这里**只是显示**，真正的拒绝在 Base.try_enqueue_soldier() 里。
		sb.disabled = gold < sd.build_cost or queue_full
	_refresh_queue()
	if hint_label != null:
		if bm != null and bm.is_placing():
			hint_label.text = "放置模式：左键放下，右键 / Esc 取消"
		else:
			hint_label.text = "点塔进放置模式；点兵入生产队列（选中兵后按 A 再点地面 = 攻击移动）"

# 队列显示：数量 + 队首那只的生产进度。每帧由 _process 调（只读，不改任何状态）。
func _refresh_queue() -> void:
	if queue_label == null:
		return
	# 【U2-改】队列属于「有生产能力的建造者」，不再找基地 ✗（谁有队列能力就显示谁的）✓
	var bld = _builder
	if bld == null or not is_instance_valid(bld) or not bld.has_method("queue_size"):
		queue_label.text = "队列 ——"
		if queue_bar != null:
			queue_bar.value = 0.0
		return
	queue_label.text = "队列 %d / %d" % [bld.queue_size(), bld.queue_capacity()]
	if queue_bar != null:
		queue_bar.value = bld.production_progress() * 100.0
