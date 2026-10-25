# scenes/ui/hero_stats_panel.gd
# 选中单位的属性面板：**只负责展示**，不持有任何属性数据（数从 StatBlock 的最终值读）。
# 订阅 EventBus.selection_changed（换选中）+ talent_slot_updated（抽卡/移除后重读）
#   + hero_exp_changed（打怪加经验，即使没升级也要刷经验条）+ hero_leveled_up（升级）。
extends CanvasLayer

# 用 RichTextLabel 而不是 Label：绿字要真的**染成绿色**（bbcode），Label 做不到。
@onready var info_label: RichTextLabel = get_node_or_null("InfoLabel")

# 绿字的颜色（War3 惯例：白字是本体数值，绿字是加成部分）
const GREEN := "#4ade80"

var _selected: Array = []

func _ready() -> void:
	EventBus.selection_changed.connect(_on_selection_changed)
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)
	EventBus.hero_exp_changed.connect(_on_hero_exp_changed)
	EventBus.hero_leveled_up.connect(_on_hero_leveled_up)
	# 初始化顺序：本面板可能在 SelectionController 之前或之后 ready，也可能 GameManager 数据还没齐。
	# 先等一帧再强制刷一次，避免 _ready 期间读到半成品状态。
	await get_tree().process_frame
	_refresh()

func _on_selection_changed(units: Array) -> void:
	_selected = units
	_refresh()

# 抽卡 / 移除卡之后选中单位的最终属性会变 —— 重读一次即可
func _on_talent_slot_updated(_cards: Array) -> void:
	_refresh()

# 打怪加经验（可能没升级）→ 刷经验条
func _on_hero_exp_changed(_prog) -> void:
	_refresh()

# 升级 → 属性也跟着变了，一起刷
func _on_hero_leveled_up(_prog) -> void:
	_refresh()

# 面板只认「有 stats 的选中对象」（英雄）；选中建筑 / 空 → 显示未选中
func _selected_unit():
	for u in _selected:
		if is_instance_valid(u) and u.get("stats") != null:
			return u
	return null

func _refresh() -> void:
	if info_label == null:
		return
	var unit = _selected_unit()
	var stats = null if unit == null else unit.get("stats")
	if stats == null:
		info_label.text = "未选中英雄"
		return

	# 第一行：等级 / 经验 / 技能点。英雄节点上挂的是 hero_progress（「灵魂」）。
	var prog = unit.get("hero_progress")
	var line0 := "（无进度数据）"
	if prog != null:
		var need: int = prog.exp_to_next()
		# ⚠️ 满级时 exp_to_next() 返回 0（「没有下一级」的哨兵），**必须判 0**，
		#    否则会显示成 x/0。
		var exp_text: String = "满级" if need <= 0 else "%d / %d" % [prog.current_exp, need]
		line0 = "Lv %d   经验 %s   技能点 %d" % [prog.current_level, exp_text, prog.skill_points]
	else:
		# 塔 / 兵这类「无 HeroProgress 的属性消费者」没有等级与经验（第九刀 / 第十一刀）：
		# 它们靠 stats 字段被本面板认出来（见 _selected_unit），所以攻/防/血/射程都能看，
		# 但第 0 行不该显示「（无进度数据）」这种像是出错的文案。
		var tower_d = unit.get("tower_data")
		var soldier_d = unit.get("soldier_data")
		if tower_d != null:
			line0 = "%s（建筑，无等级）" % tower_d.unit_name
		elif soldier_d != null:
			line0 = "%s（兵，无等级）" % soldier_d.unit_name
		else:
			line0 = "建筑 / 单位"

	# 力敏智 / 攻防 / 攻速等都是 War3 式「白字 (+绿字)」：绿字 = 百分比带来的那部分。
	# 例：力 264 (+240) 表示白字 24、绿字 240 —— 攻 = 白板 + 1 × 白字力。
	var hp_raw = unit.get("current_hp")
	var cur_hp: float = 0.0 if hp_raw == null else float(hp_raw)
	var line1 := "%s   %s   %s" % [
		_stat_text(stats, StatBlock.StatType.STR, "力", 0),
		_stat_text(stats, StatBlock.StatType.AGI, "敏", 0),
		_stat_text(stats, StatBlock.StatType.INT, "智", 0)]
	# 攻那行附上**换算验算**：攻 = 白板攻 + 1 × 主属性（主属性用的是含绿字的最终值）。
	# 这一行是给玩家对账用的 —— 「力 154 为什么攻只有 204」被问过三次，直接写在面板上。
	var atk_derivation := ""
	var prog_a = unit.get("hero_progress")
	if prog_a != null and prog_a.hero_data != null:
		var pa: int = prog_a.hero_data.primary_attr
		atk_derivation = "  (= 白板%.0f + 1×主属性%.0f)" % [
			prog_a.hero_data.attack, stats.get_final(pa)]
	var line2 := "%s%s   %s   血 %.0f / %s" % [
		_stat_text(stats, StatBlock.StatType.ATTACK, "攻", 0),
		atk_derivation,
		_stat_text(stats, StatBlock.StatType.DEFENSE, "防", 0),
		cur_hp,
		_stat_text(stats, StatBlock.StatType.MAX_HP, "", 0)]
	var line3 := "%s   %s   %s" % [
		_stat_text(stats, StatBlock.StatType.ATTACK_SPEED, "攻速", 2),
		_stat_text(stats, StatBlock.StatType.MOVE_SPEED, "移速", 0),
		_stat_text(stats, StatBlock.StatType.ATTACK_RANGE, "射程", 0)]
	info_label.text = "%s\n%s\n%s\n%s" % [line0, line1, line2, line3]

# War3 式属性文本：**白字 +绿字**（白字是本体数值，绿字是加成）。
# 例：力 14 +140 → 白字 14、绿字 140，总计 154。
#
# 【格式曾经写反过】早先写成「总计 (+绿字)」= "154 (+140)"，结果被读成「白字 154 + 绿字 140」，
#   于是"力 294 为什么攻才 204"看起来像 bug。War3 的写法是白字在前、绿字在后，改成它。
#
# 注意：攻 / 血这类**换算产物算白字** —— 主属性带来的攻击属于本体数值，
#   所以「力 14 +140」的**总计 154** 会体现在攻的白字里（攻 = 白板攻 + 154），攻自己的绿字是 0。
func _stat_text(stats, stat: int, label: String, decimals: int) -> String:
	var base_v: float = stats.get_base(stat)
	var bonus_v: float = stats.get_final(stat) - base_v
	var fmt := "%." + str(decimals) + "f"
	var name_part := (label + " ") if label != "" else ""
	if absf(bonus_v) < 0.005:
		return (name_part + fmt) % base_v
	return (name_part + fmt + " [color=" + GREEN + "]+" + fmt + "[/color]") % [base_v, bonus_v]
