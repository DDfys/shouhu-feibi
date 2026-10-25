# scenes/ui/skill_bar.gd
# 技能栏（第十四刀批 2A：3 槽固定 → **12 槽动态** + 被动光环独立一格）。
#
# 【布局】底部中央，**4 格一行、共 3 行**（Q W E R / A S D F / Z X C V）；**右侧单独一格是被动光环**：
#   常亮、不可点、无冷却、不响应按键 —— 它不占技能槽索引（数据仍是 `UnitData.auras`）。
# 【键位标签的单一来源是 InputMap】不是本地常量表：`rebind_skill_slot()` 换键后标签自动跟着变，
#   不会出现「栏上写着 Q、实际按 T 才触发」的双真相。
# 【数据源】结构变化走 EventBus 信号；**冷却数值每帧从技能书读**（连续变化的值，做成信号更差）。
# 【层号 11】HUD 10 / 天赋弹窗 20。**全屏 Control 一律 MOUSE_FILTER_IGNORE**（否则吃掉世界点击）。
extends CanvasLayer

const SLOTS_PER_ROW := 4
const SLOT_SIZE := Vector2(52, 52)
const GROUP_SEP := 10

var _hero = null
var _buttons: Array[Button] = []        # 12 个技能格（索引 = 槽位索引）
const TipScript := preload("res://scenes/ui/info_tip.gd")   # 浮窗脚本（不用全局类 ✓ 见 info_tip.gd 头注释）
var tip: PanelContainer = null          # 技能详情浮窗（悬停技能格时显示 ✓ 用户要求）
var _status: Array[Label] = []
var _key_labels: Array[Label] = []
var _passive_button: Button = null
var _passive_status: Label = null
# 天赋授予的**被动技能**（PASSIVE 档）占的格子（第十五刀批次 B）：常亮、不可点、不响应按键，
# 与光环格并列显示；数量上限 MAX_PASSIVE_SKILLS（超出只显示前几个）
const MAX_PASSIVE_SKILLS := 3
var _passive_skill_cells: Array = []      # [{col, btn, st}]
var _points_label: Label = null
var _bar: HBoxContainer = null            # 技能格那一行（U2 之后可能被「右下角指令区」摘走）
var _flash_slot := -1
var _flash_left := 0.0

# 详情浮窗（懒建 ✓ `z_index` 拉高：技能栏嵌在指令区面板里，浮窗要盖在它上面 ✓）
func _ensure_tip() -> PanelContainer:
	if tip == null:
		tip = TipScript.new()
		tip.name = "SkillTip"
		tip.z_index = 100
		add_child(tip)
	return tip

func _on_slot_hover(idx: int, btn: Button) -> void:
	var book = null if _hero == null else _hero.skill_book()
	var sk: SkillData = null if book == null else book.skill_in_slot(idx)
	if sk == null:
		return                      # 空格子不弹详情 ✓
	var t := _ensure_tip()
	# 【U9】格子里不显示的信息（键位 / 等级 / 状态 / 冷却）全部放这里 ✓
	var book2 = null if _hero == null else _hero.skill_book()
	var lv: int = 0 if book2 == null else book2.level_of(idx)
	var cd: float = 0.0 if book2 == null else book2.cooldown_left(idx)
	var extra := "键位 %s    等级 %s    冷却 %s" % [
		slot_key_text(idx),
		("未学习" if lv <= 0 else ("Lv%d" % lv)),
		("就绪" if cd <= 0.01 else ("%.1f 秒" % cd)),
	]
	t.fill(sk.id(), TipScript.skill_title(sk), extra + "\n" + TipScript.skill_body(sk))
	t.show_at(btn)

func _on_slot_unhover() -> void:
	if tip != null:
		tip.hide_tip()

func _ready() -> void:
	_build_ui()
	EventBus.selection_changed.connect(_on_selection_changed)
	EventBus.skill_learned.connect(_on_skill_learned)
	EventBus.skill_points_changed.connect(_on_points_changed)
	EventBus.skill_cast.connect(_on_skill_cast)
	# 卡可以授予技能 / 光环 / 被动（第十五刀）→ 天赋格一变，面板必须跟着刷（否则被动格永远不出现 ✗）
	EventBus.talent_slot_updated.connect(_on_talent_changed)
	EventBus.hero_form_changed.connect(_on_form_changed)
	refresh()

func _build_ui() -> void:
	var root := Control.new()
	root.name = "Root"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE    # 铁律，见文件头
	add_child(root)

	var outer := HBoxContainer.new()
	_bar = outer
	outer.name = "Bar"
	outer.add_theme_constant_override("separation", 18)
	outer.anchor_left = 0.5
	outer.anchor_right = 0.5
	outer.anchor_top = 1.0
	outer.anchor_bottom = 1.0
	outer.grow_horizontal = Control.GROW_DIRECTION_BOTH
	outer.grow_vertical = Control.GROW_DIRECTION_BEGIN
	outer.offset_bottom = -14.0
	outer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(outer)

	var grid := VBoxContainer.new()
	grid.name = "Grid"
	grid.add_theme_constant_override("separation", 6)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	outer.add_child(grid)

	var n := SkillData.SLOT_COUNT
	for row in range(int(ceil(float(n) / float(SLOTS_PER_ROW)))):
		var row_box := HBoxContainer.new()
		row_box.name = "Row" + str(row)
		row_box.add_theme_constant_override("separation", GROUP_SEP)
		row_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		grid.add_child(row_box)
		for col in range(SLOTS_PER_ROW):
			var idx: int = row * SLOTS_PER_ROW + col
			if idx >= n:
				break
			row_box.add_child(_make_cell(idx))

	# 被动光环：独立一格（右侧，与技能格隔开）
	outer.add_child(_make_passive_cell())
	for i in range(MAX_PASSIVE_SKILLS):
		var cell := _make_passive_skill_cell(i)
		outer.add_child(cell["col"])
		cell["col"].visible = false            # 默认隐藏，refresh() 里按实际数量显示
		_passive_skill_cells.append(cell)

	_points_label = Label.new()
	_points_label.name = "Points"
	_points_label.anchor_left = 0.5
	_points_label.anchor_right = 0.5
	_points_label.anchor_top = 1.0
	_points_label.anchor_bottom = 1.0
	_points_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_points_label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_points_label.offset_bottom = -160.0
	_points_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_points_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_points_label)

# 一个技能格：键位标签 / 按钮 / 状态标签
func _make_cell(idx: int) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.name = "Slot" + str(idx)
	col.add_theme_constant_override("separation", 2)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var kl := Label.new()
	kl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# 【U9·用户拍板】技能格**不再显示键位字母**（Q/W/E/R… ✓）—— 键位/等级/冷却等信息全部交给**悬停详情** ✓
	#   ⚠️ 标签留着但 `visible = false`：`slot_key_text()` / 自检读的仍是**文本** ✓ 不受影响 ✓
	kl.visible = false
	col.add_child(kl)
	var btn := Button.new()
	btn.custom_minimum_size = SLOT_SIZE
	btn.expand_icon = true
	btn.focus_mode = Control.FOCUS_NONE
	# 技能格底图接口（`UITheme.SKILL_CELL_TEXTURE` ✓ 留空 → 默认按钮样式 ✓）
	var cell_sb := UITheme.skill_cell_style()
	if cell_sb != null:
		btn.add_theme_stylebox_override("normal", cell_sb)
	btn.pressed.connect(_on_slot_pressed.bind(idx))
	# 【U5·用户要求】技能格**鼠标悬停显示技能详情** ✓（共用 InfoTip ✓）
	btn.mouse_entered.connect(_on_slot_hover.bind(idx, btn))
	btn.mouse_exited.connect(_on_slot_unhover)
	col.add_child(btn)
	var st := Label.new()
	st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# 【U9】格子里的「空 / 未学习 / Lv1」也不再显示 ✓（冷却用格子变暗表示 ✓ 数字在悬停里 ✓）
	#   同样只隐藏不清空 → `slot_status_text()` 与自检照旧 ✓
	st.visible = false
	col.add_child(st)
	_key_labels.append(kl)
	_buttons.append(btn)
	_status.append(st)
	return col

# 被动技能格（PASSIVE 档）：结构与光环格一样，但图标来自技能、状态文字统一显示「被动」
func _make_passive_skill_cell(idx: int) -> Dictionary:
	var col := VBoxContainer.new()
	col.name = "PassiveSkill" + str(idx)
	col.add_theme_constant_override("separation", 2)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var kl := Label.new()
	kl.text = "被动"
	kl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(kl)
	var btn := Button.new()
	btn.custom_minimum_size = SLOT_SIZE
	btn.expand_icon = true
	btn.focus_mode = Control.FOCUS_NONE
	btn.disabled = true                      # 被动技能：不响应点击、也不响应按键（不占技能槽）
	col.add_child(btn)
	var st := Label.new()
	st.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	st.text = "被动"
	col.add_child(st)
	return {"col": col, "btn": btn, "st": st}

# 只读入口（自检用）：可见的被动技能格数 / 第 i 格的状态文字
func passive_skill_visible_count() -> int:
	var n := 0
	for c in _passive_skill_cells:
		if (c["col"] as Control).visible:
			n += 1
	return n

func passive_skill_text(i: int) -> String:
	if i < 0 or i >= _passive_skill_cells.size():
		return ""
	return (_passive_skill_cells[i]["st"] as Label).text

func _make_passive_cell() -> VBoxContainer:
	var col := VBoxContainer.new()
	col.name = "Passive"
	col.add_theme_constant_override("separation", 2)
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var kl := Label.new()
	kl.text = "被动"
	kl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(kl)
	_passive_button = Button.new()
	_passive_button.custom_minimum_size = SLOT_SIZE
	_passive_button.expand_icon = true
	_passive_button.focus_mode = Control.FOCUS_NONE
	_passive_button.disabled = true                     # 被动：永远不可点
	col.add_child(_passive_button)
	_passive_status = Label.new()
	_passive_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_passive_status.visible = false   # 【U9】被动词条也交给悬停 ✓（文本照旧 ✓）
	col.add_child(_passive_status)
	return col

# ---------- 只读入口（自检 / 调试：别去猜节点路径）----------

# 【U2：并入右下角指令区】把技能栏内容（技能格那一行 + 技能点文字）从自己的 CanvasLayer 里**摘出来**，
# 交给调用方（右下角指令区的 SkillHost）。
# · 摘出来后由**容器的流式布局**接管位置 —— 容器会忽略锚点，所以不用改锚点 ✓
# · **独立实例化完全不受影响**（自检 z15/z66/z67 与「没并入时」的用法照旧）✓
func take_content() -> Array:
	var out: Array = []
	for n in [_bar, _points_label]:
		if n == null or not is_instance_valid(n):
			continue
		var p: Node = n.get_parent()
		if p != null:
			p.remove_child(n)
		out.append(n)
	return out

func slot_button(i: int) -> Button:
	return _buttons[i] if i >= 0 and i < _buttons.size() else null

func slot_status_text(i: int) -> String:
	return "" if i < 0 or i >= _status.size() else _status[i].text

# 键位标签：**从 InputMap 现读**（重绑自动生效）
func slot_key_text(i: int) -> String:
	if i < 0 or i >= SkillData.SLOT_COUNT:
		return ""
	var action: String = SelectionController.ACTION_SKILL_SLOT + str(i)
	if not InputMap.has_action(action):
		return "—"
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey:
			return OS.get_keycode_string((ev as InputEventKey).physical_keycode)
	return "—"

func passive_button() -> Button:
	return _passive_button

func passive_status_text() -> String:
	return "" if _passive_status == null else _passive_status.text

func slot_count() -> int:
	return _buttons.size()

func current_hero():
	return _hero

func points_text() -> String:
	return "" if _points_label == null else _points_label.text

func _process(delta: float) -> void:
	if _hero != null:
		var book = _hero.skill_book()
		if book != null:
			for i in range(SkillData.SLOT_COUNT):
				if book.level_of(i) <= 0:
					continue
				var cd: float = book.cooldown_left(i)
				_status[i].text = ("%.1fs" % cd) if cd > 0.01 else ("Lv%d" % book.level_of(i))
	if _flash_left > 0.0:
		_flash_left = maxf(0.0, _flash_left - delta)
		if _flash_left <= 0.0 and _flash_slot >= 0 and _flash_slot < _buttons.size():
			_flash_slot = -1
			refresh()

# ---------- 刷新 ----------

func refresh() -> void:
	for i in range(SkillData.SLOT_COUNT):
		_key_labels[i].text = slot_key_text(i)
		_refresh_slot(i)
	# 被动光环格：常亮、不可点、无冷却（与技能格分开刷，见文件头）
	var aura: AuraData = null if _hero == null else _first_aura(_hero)
	_passive_button.icon = null if aura == null else aura.icon
	_passive_status.text = ("被动" if aura != null else "无被动") if _hero != null else "—"
	# 天赋授予的被动技能（PASSIVE 档）：有几个显示几个（超出 MAX_PASSIVE_SKILLS 的忽略）
	var passives: Array = []
	if _hero != null and _hero.has_method("passive_granted_skills"):
		passives = _hero.passive_granted_skills()
	for i in range(_passive_skill_cells.size()):
		var cell: Dictionary = _passive_skill_cells[i]
		var col: Control = cell["col"]
		if i >= passives.size():
			col.visible = false
			continue
		col.visible = true
		var ps: SkillData = passives[i]
		var btn: Button = cell["btn"]
		btn.icon = null if ps == null else ps.icon
		btn.tooltip_text = "" if ps == null else ps.id()
		(cell["st"] as Label).text = "被动"
	if _points_label != null:
		# 【U2-改】技能点只有「有技能点体系」的单位才有（英雄 ✓）；塔 / 兵 / 基地 / 怪的技能是**天生会**的 → 没有点数可花 ✓
		#   ⚠️ 必须 has_method 守卫：面板现在认任意有技能书的单位，直接调用会在塔上报「Nonexistent function」✗
		var has_points: bool = _hero != null and _hero.has_method("skill_points_available")
		_points_label.text = ("技能点 %d" % _hero.skill_points_available()) if has_points else "技能点 —"

func _refresh_slot(i: int) -> void:
	var btn := _buttons[i]
	var st := _status[i]
	var flashing: bool = (i == _flash_slot and _flash_left > 0.0)
	if _hero == null:
		btn.icon = null
		btn.disabled = true
		btn.modulate = Color(0.55, 0.55, 0.55)
		st.text = "—"
		return
	var book = _hero.skill_book()
	var sk: SkillData = null if book == null else book.skill_in_slot(i)
	if sk == null:
		btn.icon = null
		btn.disabled = true
		btn.modulate = Color(0.45, 0.45, 0.45)
		st.text = "空"
		return
	btn.icon = sk.icon
	btn.disabled = false
	var lv: int = book.level_of(i)
	var cd: float = book.cooldown_left(i)
	if flashing:
		btn.modulate = Color(1.5, 1.4, 0.7)
	elif lv <= 0:
		btn.modulate = Color(0.6, 0.6, 0.6)
		st.text = "未学习"
	elif cd > 0.01:
		btn.modulate = Color(0.65, 0.65, 0.8)
		st.text = "%.1fs" % cd
	else:
		btn.modulate = Color.WHITE
		st.text = "Lv%d" % lv


# 被动格显示的光环：取**当前形态**的光环集（第十四刀批 2B 修）。
# ⚠️ 原来读的是 `hero_progress.hero_data`（灵魂白板）—— 临时变身换了形态之后，
#   面板会继续显示**旧形态**的光环，与场上实际生效的不一致。
func _first_aura(unit) -> AuraData:
	var list: Array = []
	if unit != null and unit.has_method("current_auras"):
		list = unit.current_auras()          # 英雄：形态光环 + 天赋授予光环（同一份口径）✓
	elif unit != null and unit.has_method("unit_data"):
		var d: UnitData = unit.unit_data()   # 【U2-改】其它单位：直接读它白板上的 auras ✓（塔/兵/基地/怪都有）
		if d != null:
			list = d.auras
	return null if list.is_empty() else list[0]

# ---------- 信号 ----------

func _on_selection_changed(units: Array) -> void:
	_hero = null
	# 【U2-改：能力判定，不是类型判定】旧代码用 `has_method("cast_skill_slot")` 过滤 ✗ —— 那是英雄独有的方法，
	#   于是选中塔 / 兵 / 基地就什么都不显示 ✗。war3 里建筑与小兵都有技能，所以改成：「**有技能书就显示**」✓
	for u in units:
		if u != null and is_instance_valid(u) and u.has_method("skill_book") and u.skill_book() != null:
			_hero = u
			break
	refresh()

func _on_skill_learned(_hero_id: int, _slot: int, _skill_id: String, _level: int) -> void:
	refresh()

func _on_points_changed(_hero_id: int, _points: int) -> void:
	refresh()

# 天赋格变化（卡进 / 出 / 进化）：授予的技能、光环、被动都可能变 → 整栏刷新
func _on_talent_changed(_cards: Array) -> void:
	refresh()

# 形态变化（变身）：技能集与光环集整体换 → 整栏刷新
func _on_form_changed(_hero_id: int, _form_id: String, _is_permanent: bool) -> void:
	refresh()

func _on_skill_cast(_hero_id: int, slot: int, skill_id: String) -> void:
	_flash_slot = slot
	_flash_left = 0.25
	print("[SkillBar] 释放 %s（槽 %d）" % [skill_id, slot])
	refresh()

# 点击槽位 = 花技能点学习 / 升级（**键盘只管释放**，所以点击不会误放技能）
# 点击槽位 = 学习 / 升级（**只有有技能点体系的单位能学** —— 英雄 ✓；塔 / 兵 / 基地的技能是**天生会**的 ✓）
func _on_slot_pressed(i: int) -> void:
	if _hero == null or not _hero.has_method("learn_skill_slot"):
		return
	if _hero == null:
		return
	var r: Dictionary = _hero.learn_skill_slot(i)
	print("[SkillBar] 点槽 %d → ok=%s reason=%s 等级=%d"
		% [i, str(r.get("ok", false)), String(r.get("reason", "")), int(r.get("level", 0))])
	refresh()
