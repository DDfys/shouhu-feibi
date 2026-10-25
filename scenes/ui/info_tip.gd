# scenes/ui/info_tip.gd
# 【通用信息浮窗 —— 技能格 / 建造按钮 共用】第十五刀 U5（用户要求）
#
# 用户原话：「技能格鼠标悬停加上显示技能详情，建造同理显示建造单位的详情（数值和技能）」✓
# 与 `CardTip`（天赋卡详情 ✓ 天赋页用）分开：那边是**卡**，这边是**技能 / 单位** ✓ 都只负责画 ✓
# ⚠️ **故意不写 class_name** ✗ —— 这个浮窗与全局类表有冲突风险（`InfoTip` / `DetailTip` 都报过
#   `hides a global script class` ✗），改用 `preload("res://scenes/ui/info_tip.gd")` 引用 ✓（见 skill_bar / build_panel）
extends PanelContainer

var last_key: String = ""      # 最近一次填的标识（自检用：技能 id / 单位 id ✓）
var _title: Label = null
var _body: Label = null

func _ready() -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = UITheme.BG_SOLID
	sb.border_color = UITheme.BORDER
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 10.0
	sb.content_margin_right = 10.0
	sb.content_margin_top = 8.0
	sb.content_margin_bottom = 8.0
	add_theme_stylebox_override("panel", sb)
	custom_minimum_size = Vector2(320.0, 0.0)
	mouse_filter = Control.MOUSE_FILTER_IGNORE   # 绝不吃鼠标，否则 hover 会抖 ✓
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	add_child(box)
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 16)
	_title.add_theme_color_override("font_color", UITheme.TEXT)
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_body = Label.new()
	_body.add_theme_font_size_override("font_size", 13)
	_body.add_theme_color_override("font_color", UITheme.TEXT_DIM)
	_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.custom_minimum_size = Vector2(300.0, 0.0)   # 同 CardTip：换行 Label 必须给显式宽度 ✓
	_body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(_title)
	box.add_child(_body)
	visible = false

func fill(key: String, title: String, body: String) -> void:
	last_key = key
	_title.text = title
	_body.text = body
	visible = true

func show_at(anchor: Control) -> void:
	if anchor == null or not is_instance_valid(anchor):
		return
	var r := anchor.get_global_rect()
	# 优先摆在控件**左上方**（右下角的技能栏往左摆才不会被屏幕切掉 ✓）
	var w: float = maxf(size.x, custom_minimum_size.x)
	var x: float = r.position.x - w - 8.0
	if x < 8.0:
		x = r.position.x
	global_position = Vector2(x, maxf(8.0, r.position.y - size.y - 8.0))

func hide_tip() -> void:
	visible = false

func title_text() -> String:
	return "" if _title == null else _title.text

func body_text() -> String:
	return "" if _body == null else _body.text

# ---------- 把「技能 / 单位」变成两行文本（两处调用共用同一份口径 ✓）----------

static func skill_title(sk: SkillData) -> String:
	return "" if sk == null else "%s（%s）" % [sk.skill_name, skill_mode_name(sk)]

# ⚠️ `SkillData` **没有** level / effect_text 字段 ✗ —— 详情只能由**真实存在的字段**拼：
#   冷却 / 可升级数 / 目标 / 范围 / 持续 / 效果条数与摘要 ✓（以后 SkillData 加了描述字段，这里补一行即可 ✓）
static func skill_body(sk: SkillData) -> String:
	if sk == null:
		return ""
	var lines: Array = []
	lines.append("冷却 %.1f 秒    可升 %d 级    每级 +%d%%" % [sk.cooldown, sk.max_level, int(round(sk.power_per_level * 100.0))])
	lines.append("目标：%s · %s    范围 %.0f" % [skill_target_name(sk), skill_mode_name(sk), sk.range])
	if sk.duration > 0.0:
		lines.append("持续 %.1f 秒" % sk.duration)
	if sk.effects.is_empty() and sk.actions.is_empty():
		lines.append("效果：无")
	else:
		lines.append("效果：")
		for e in sk.effects:
			lines.append("  · " + effect_line(e))
		for a in sk.actions:
			lines.append("  · 行为效果：%s" % (a.get_script().get_global_name() if a != null and a.get_script() != null else "?"))
	return "\n".join(lines)

# 一条 CardEffect 的摘要（属性型写「属性 +值」，其它写脚本类名 ✓）
static func effect_line(e) -> String:
	if e == null:
		return "?"
	if e is StatModifierEffect:
		var sm := e as StatModifierEffect
		var name := StatBlock.stat_display_name(sm.stat_type)
		var val := sm.value * 100.0 if StatBlock.is_ratio_stat(sm.stat_type) else sm.value
		var unit := "%" if StatBlock.is_ratio_stat(sm.stat_type) else ""
		var kind: String = ["+", "×", "+"][int(sm.value_type)]
		return "%s %s%.1f%s" % [name, kind, val, unit]
	var s: Script = e.get_script()
	return s.get_global_name() if s != null else String(e)

static func skill_mode_name(sk: SkillData) -> String:
	match sk.target_mode:
		SkillData.TargetMode.SELF: return "自身"
		SkillData.TargetMode.UNIT: return "指定单位"
		SkillData.TargetMode.POINT: return "指定地点"
		SkillData.TargetMode.DIRECTION: return "指定方向"
	return "未知"

static func skill_target_name(sk: SkillData) -> String:
	match sk.target_filter:
		SkillData.TargetFilter.SELF: return "自己"
		SkillData.TargetFilter.FRIENDLY: return "友方"
		SkillData.TargetFilter.ENEMY: return "敌方"
	return "未知"

# 建造按钮的详情：**数值 + 技能**（用户要求「显示建造单位的详情（数值和技能）」✓）
# ⚠️ `build_cost` 只在 `TowerData` 上（不在 UnitData ✗）→ 用 get() 取，兵没有就不显示 ✓
static func unit_title(d: UnitData) -> String:
	if d == null:
		return ""
	var cost = d.get("build_cost")
	if cost == null:
		return d.unit_name
	return "%s（造价 %d）" % [d.unit_name, int(cost)]

static func unit_body(d: UnitData) -> String:
	if d == null:
		return ""
	var lines: Array = []
	lines.append("生命 %d    攻击 %d    防御 %d" % [int(d.max_hp), int(d.attack), int(d.defense)])
	lines.append("射程 %d    攻速 %.2f    移速 %d" % [int(d.attack_range), d.attack_speed, int(d.move_speed)])
	if d.skills.is_empty():
		lines.append("技能：无")
	else:
		lines.append("技能：")
		for sk in d.skills:
			if sk != null:
				lines.append("  · %s（%s）" % [sk.skill_name, skill_mode_name(sk)])
	if not d.auras.is_empty():
		lines.append("光环 %d 个" % d.auras.size())
	return "\n".join(lines)
