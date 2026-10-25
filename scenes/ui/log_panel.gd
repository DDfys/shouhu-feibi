# scenes/ui/log_panel.gd
# 【滚动日志面板】第十五刀 U1 —— 位置由 HUD 摆到「屏幕最左、垂直中偏下」。
#
# 【零逻辑】它**只订阅 EventBus 并把文案追加到列表**：不读 GameManager、不判断游戏状态 ✓
# 行数上限 `UITheme.LOG_LINES`，超了顶掉最老的（不会无限长高）✓
class_name LogPanel
extends PanelContainer

var _list: VBoxContainer = null
var _lines: Array[Label] = []

func _ready() -> void:
	# 面板底：贴图接口（`UITheme.LOG_PANEL_TEXTURE` ✓）—— 留空就用纯色底 ✓
	UITheme.apply_panel_bg(self, UITheme.LOG_PANEL_TEXTURE)
	var sb: StyleBoxFlat = get_theme_stylebox("panel") as StyleBoxFlat
	if sb != null:
		sb.content_margin_left = 10.0
		sb.content_margin_right = 10.0
		sb.content_margin_top = 8.0
		sb.content_margin_bottom = 8.0
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 2)
	_list.clip_contents = true
	add_child(_list)
	# 事件 → 文案（全部是「发生了什么」，不含任何判断）
	EventBus.card_drawn.connect(_on_card_drawn)
	EventBus.wave_started.connect(_on_wave_started)
	EventBus.wave_cleared.connect(_on_wave_cleared)
	EventBus.tower_built.connect(_on_tower_built)
	EventBus.soldier_queued.connect(_on_soldier_queued)
	EventBus.skill_learned.connect(_on_skill_learned)
	EventBus.hero_form_changed.connect(_on_form_changed)
	EventBus.boss_spawned.connect(_on_boss_spawned)
	EventBus.boss_died.connect(_on_boss_died)
	EventBus.base_hp_changed.connect(_on_base_hp)
	EventBus.game_over.connect(_on_game_over)
	EventBus.game_victory.connect(_on_game_victory)

# 追加一行（对外唯一入口；自检直接调它 ✓）
func add_log(text: String, color := UITheme.TEXT) -> void:
	if _list == null:
		return
	var lb := Label.new()
	lb.text = text
	lb.add_theme_color_override("font_color", color)
	lb.add_theme_font_size_override("font_size", 14)   # U4：日志面板放大后字号跟着放大 ✓
	lb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list.add_child(lb)
	_lines.append(lb)
	while _lines.size() > UITheme.LOG_LINES:
		var old: Label = _lines[0]
		_lines.remove_at(0)
		if is_instance_valid(old):
			old.queue_free()

func line_count() -> int:
	return _lines.size()

func last_text() -> String:
	return "" if _lines.is_empty() else _lines[_lines.size() - 1].text

func clear_lines() -> void:
	for lb in _lines:
		if is_instance_valid(lb):
			lb.queue_free()
	_lines.clear()

# ---------- 事件文案 ----------
func _on_card_drawn(card_data: Resource) -> void:
	var nm: String = "?" if card_data == null else String(card_data.get("card_name"))
	var r: int = -1 if card_data == null else int(card_data.get("rarity"))
	var tag := "" if r < 0 else "[%s]" % UITheme.rarity_name(r)
	add_log("获得天赋：%s %s" % [nm, tag], UITheme.GOLD)

func _on_wave_started(wave_index: int) -> void:
	add_log("第 %d 波开始" % wave_index, UITheme.ACCENT)

func _on_wave_cleared(wave_index: int) -> void:
	add_log("第 %d 波已清空" % wave_index, UITheme.GREEN)

func _on_tower_built(tower_data: Resource, _pos: Vector2) -> void:
	add_log("建造：%s" % ("?" if tower_data == null else String(tower_data.get("unit_name"))))

func _on_soldier_queued(soldier_data: Resource) -> void:
	add_log("生产：%s" % ("?" if soldier_data == null else String(soldier_data.get("unit_name"))))

func _on_skill_learned(_hero_id: int, _slot: int, skill_id: String, level: int) -> void:
	add_log("学习技能：%s Lv%d" % [skill_id, level])

func _on_form_changed(_hero_id: int, form_id: String, is_permanent: bool) -> void:
	add_log("变身：%s（%s）" % [form_id, "永久" if is_permanent else "临时"], UITheme.ACCENT)

func _on_boss_spawned(boss: Node2D) -> void:
	add_log("BOSS 出现：%s" % ("?" if boss == null else boss.name), UITheme.RED)

func _on_boss_died(boss: Node2D) -> void:
	add_log("BOSS 被击杀：%s" % ("?" if boss == null else boss.name), UITheme.GREEN)

func _on_base_hp(_peer_id: int, current: float, max_hp: float) -> void:
	# 只在**整数血量变化**时记一行（事件本身已经是「变化才发」，这里再挡一次小数抖动）
	var now := int(ceil(current))
	if now == _last_base_hp:
		return
	_last_base_hp = now
	add_log("基地血量：%d / %d" % [now, int(ceil(max_hp))], UITheme.RED if now * 2 < int(ceil(max_hp)) else UITheme.TEXT_DIM)

var _last_base_hp := -99999

func _on_game_over() -> void:
	add_log("游戏结束", UITheme.RED)

func _on_game_victory() -> void:
	add_log("胜利！", UITheme.GOLD)
