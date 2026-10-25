# scenes/ui/hud.gd
# 战斗 HUD（第十五刀 U1 重做，对齐参考图1 的「黄框 + 红框 + 左侧日志」）。
#
# 布局（1920×1080 基准，全部**锚点**定位，换分辨率不错位）：
#   · 顶栏（黄框）  ：金币 + 增量 ｜ 基地血量 + 增量 ｜ 第 N 波 ｜ 准备倒计时 ｜ 时钟 ｜ 准备 ｜ 退出游戏
#   · 底部中间（红框）：单位面板 = 头像（占位）+ 名字 + 血条 / 经验条 + 两栏属性（每项带**绿字增量**）
#   · 屏幕最左、中偏下：滚动日志面板（LogPanel，见 log_panel.gd）
#   · Boss 血条保留原样（节点名 BossBox / BossBox/BossBar / BossBox/BossName **不能改**：自检 W4 按路径取）
#
# 【数据源】全部由 **EventBus 信号**驱动，不在信号回调里抓 GameManager。
#   唯一例外是 _ready 里的**一次性初始读取** —— 生产者（GameManager / Base）的 _ready
#   比 HUD 早，它们的首次广播 HUD 收不到；不读一次会一直显示占位符。
#   「准备」按钮要拿 WaveManager 去点一次跳过准备 —— 那是**发操作**，不是读状态（原样保留）。
extends CanvasLayer

# ---- 自检与其它脚本依赖的访问点（改名会打断 R12 / W4）----
var wave_label: Label = null
var base_label: Label = null
var gold_label: Label = null
var prep_label: Label = null
var prep_button: Button = null
var result_label: Label = null
var boss_box: Control = null
var boss_name: Label = null
var boss_bar: ProgressBar = null

# ---- U1 新增 ----
var clock_label: Label = null
var top_bar: ColorRect = null     # 顶栏整条（U7 编辑模式要注册它 ✓ 之前是内联局部变量 ✗）
var settings_button: Button = null
var unit_panel: Control = null
var portrait_rect: ColorRect = null
var portrait_tex: TextureRect = null
var unit_name_label: Label = null
var unit_hp_bar: ProgressBar = null
var unit_exp_bar: ProgressBar = null
var unit_stat_label: RichTextLabel = null
var unit_stat_label_l: RichTextLabel = null
var unit_stat_label_r: RichTextLabel = null
var log_panel: LogPanel = null
var exit_button: Button = null

var _last_gold := 0
var _gold_delta := 0
var _last_base := 0.0
var _base_delta := 0.0
var _clock_accum := 0.0
var _selected = null

# 场上活着的 Boss 列表（按出场顺序）。同一时刻实际只会有一只 ——
#   本波怪全死才开下一波，所以「上只没死、下只又来」构造不出来；列表只是为了多 Boss 不留坑。
var _bosses: Array = []

func _ready() -> void:
	_build_top()
	_build_unit_panel()
	_build_log()
	_build_boss()
	_build_result()
	# 注册进 UI 编辑模式（方案 C ✓ 服务不存在就跳过 ✓）
	_register_layout_panels.call_deferred()
	EventBus.ui_overlay_state_changed.connect(_on_overlay_state_changed)
	EventBus.wave_started.connect(_on_wave_started)
	EventBus.wave_cleared.connect(_on_wave_cleared)
	EventBus.wave_prep_tick.connect(_on_prep_tick)
	EventBus.base_hp_changed.connect(_on_base_hp_changed)   # [deprecated 批1] 基地不再有血条 ✓
	# 【批 1】玩家生命值 ✓（基地血条 → 玩家血条 ✓ 用户：玩家生命值初始 100 ✓ 无上限 ✓ 不回血 ✓）
	EventBus.player_hp_changed.connect(_on_player_hp_changed)
	EventBus.gold_changed.connect(_on_gold_changed)
	EventBus.game_over.connect(_on_game_over)
	EventBus.game_victory.connect(_on_game_victory)
	EventBus.boss_spawned.connect(_on_boss_spawned)
	EventBus.boss_hp_changed.connect(_on_boss_hp_changed)
	EventBus.boss_died.connect(_on_boss_died)
	EventBus.selection_changed.connect(_on_selection_changed)
	EventBus.hero_exp_changed.connect(_on_hero_exp_changed)
	EventBus.hero_leveled_up.connect(_on_hero_leveled_up)
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)
	EventBus.hero_form_changed.connect(_on_form_changed)
	if prep_button != null:
		prep_button.pressed.connect(_on_prep_pressed)
	if boss_box != null:
		boss_box.visible = false
	if result_label != null:
		result_label.visible = false
	_show_unit(null)

	# ---- 一次性初始读取（见文件头说明）----
	_last_gold = GameManager.gold
	if gold_label != null:
		gold_label.text = "金币 %d" % GameManager.gold
	if wave_label != null:
		wave_label.text = "波次 0 / %d" % WaveManager.TOTAL_WAVES
	var p := GameManager.get_local_player()
	if base_label != null:
		# 【批 1】这一格改为**玩家生命值** ✓（无上限 ✓ 所以不显示 / 分母 ✗）
		base_label.text = "生命 ——" if p == null else "生命 %d" % p.player_hp
	if prep_label != null:
		prep_label.text = "准备 ——"
	_refresh_clock()

# ================= 界面构建（纯 UI，不含任何游戏判断）=================

# 顶栏（黄框）：一条贴顶的通栏 + 一行内容
func _build_top() -> void:
	var bar := ColorRect.new()
	bar.name = "TopBar"
	top_bar = bar          # 存成员：编辑模式要注册它 ✓
	bar.color = UITheme.BG
	bar.anchor_right = 1.0
	bar.anchor_bottom = 0.0
	bar.offset_bottom = UITheme.TOP_H
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bar)

	var row := HBoxContainer.new()
	row.name = "TopRow"
	row.anchor_right = 1.0
	row.offset_left = UITheme.PAD * 2.0
	row.offset_right = -UITheme.PAD * 2.0
	row.offset_top = 6.0
	row.offset_bottom = UITheme.TOP_H - 6.0
	row.add_theme_constant_override("separation", 18)
	bar.add_child(row)

	gold_label = _mk_label("GoldLabel", "金币 ——", UITheme.GOLD)
	# 【批 1】节点名保持 BaseLabel ✓（自检按名字找 ✓）但显示的是**玩家生命值** ✓
	base_label = _mk_label("BaseLabel", "生命 ——", UITheme.TEXT)
	wave_label = _mk_label("WaveLabel", "波次 0 / %d" % WaveManager.TOTAL_WAVES, UITheme.ACCENT)
	prep_label = _mk_label("PrepLabel", "准备 ——", UITheme.TEXT_DIM)
	clock_label = _mk_label("ClockLabel", "--:--", UITheme.TEXT_DIM)
	row.add_child(gold_label)
	row.add_child(base_label)
	row.add_child(wave_label)
	row.add_child(prep_label)
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL   # 撑开：把按钮推到最右
	row.add_child(sp)
	row.add_child(clock_label)
	prep_button = _mk_button("PrepButton", "准备（立即开波）", UITheme.ICON_PREP)
	row.add_child(prep_button)
	# 【U7·用户拍板】进编辑模式的入口 = 顶栏右侧的「设置」按钮 ✓（不用快捷键 ✓）
	settings_button = _mk_button("SettingsButton", "设置", "")
	settings_button.tooltip_text = "自定义界面：拖动面板移动、拖右下角缩放"
	settings_button.pressed.connect(_on_settings_pressed)
	row.add_child(settings_button)
	exit_button = _mk_button("ExitButton", "退出游戏", UITheme.ICON_QUIT)
	exit_button.pressed.connect(_on_exit_pressed)
	row.add_child(exit_button)
	# 【批 6.26】**调试按钮：+99999 金币** ✓（用户 2026-10-25 要求 ✓）
	#   【解耦 · 2026-10-25】受 `OS.is_debug_build()` 门控 ✓（发布版不出现 ✓ 编辑器/控制台跑照常 ✓）
	if OS.is_debug_build():
		var _dbg_gold_btn: Button = _mk_button("DebugGoldButton", "+99999 金币", "")
		_dbg_gold_btn.pressed.connect(_on_debug_gold_add)
		row.add_child(_dbg_gold_btn)

# 【U9·用户拍板】天赋页 / 抽卡 5 选 1 盖住大半屏时，单位属性面板**折叠**（隐藏 ✓），关闭后恢复 ✓
#   （技能·指令区由 BuildPanel 自己处理 ✓ 两边共用同一份「谁开着」的记录 ✓）
var _overlays_open: Dictionary = {}

func _on_overlay_state_changed(kind: String, open: bool) -> void:
	if open:
		_overlays_open[kind] = true
	else:
		_overlays_open.erase(kind)
	if unit_panel != null:
		unit_panel.visible = _overlays_open.is_empty()

func _on_settings_pressed() -> void:
	EventBus.ui_edit_mode_requested.emit(true)

# ---------- UI 编辑模式：把 HUD 的 4 块注册进布局服务（方案 C）----------
# 单独实例化 HUD（自检 ✓）时服务不存在 → 跳过 ✓ 不报错 ✓
func _register_layout_panels() -> void:
	var ui = get_tree().get_first_node_in_group("ui_layout")
	if ui == null:
		return
	ui.register("top_bar", top_bar, "顶栏")
	ui.register("unit_panel", unit_panel, "单位属性面板")
	ui.register("log_panel", log_panel, "日志")
	ui.register("boss_box", boss_box, "Boss 血条")

# 底部中间（红框）：单位面板 = 头像 + 名字 + 血条/经验条 + 两栏属性（带绿字增量）
func _build_unit_panel() -> void:
	# ⚠️ **必须是普通 `Panel`（定尺寸），不能是 `PanelContainer`** ✗ ——
	#   `PanelContainer` 会被内容撑大：选中单位后内容出现 → 面板变宽 → 压到右下角指令区 ✓（用户报的「叠在一起」就是这个 ✓）
	unit_panel = Panel.new()
	unit_panel.name = "UnitPanel"
	# 面板底：有贴图就贴图、没贴图就纯色 ✓（U4 的 UI 贴图接口 —— 换图只改 UITheme.UNIT_PANEL_TEXTURE ✓）
	UITheme.apply_panel_bg(unit_panel, UITheme.UNIT_PANEL_TEXTURE)
	unit_panel.anchor_left = 0.5
	unit_panel.anchor_right = 0.5
	unit_panel.anchor_top = 1.0
	unit_panel.anchor_bottom = 1.0
	# 红框：底部中间、往上放大（贴底留 8px）✓
	unit_panel.offset_left = -UITheme.UNIT_PANEL_W * 0.5
	unit_panel.offset_right = UITheme.UNIT_PANEL_W * 0.5
	unit_panel.offset_top = -UITheme.UNIT_PANEL_H - UITheme.BOTTOM_GAP
	unit_panel.offset_bottom = -UITheme.BOTTOM_GAP
	add_child(unit_panel)

	# 内容层：锚点铺满 + 内边距 + **裁剪**（面板尺寸固定 ✓ 内容再多也撑不大它 ✓）
	var content := MarginContainer.new()
	content.name = "UnitContent"
	content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	content.add_theme_constant_override("margin_left", 12)
	content.add_theme_constant_override("margin_right", 12)
	content.add_theme_constant_override("margin_top", 8)
	content.add_theme_constant_override("margin_bottom", 8)
	content.clip_contents = true
	unit_panel.add_child(content)

	var row := HBoxContainer.new()
	row.name = "UnitRow"
	row.add_theme_constant_override("separation", UITheme.PAD)
	row.size_flags_vertical = Control.SIZE_SHRINK_CENTER   # 整行在面板里垂直居中（面板比内容高 ✓）
	content.add_child(row)

	# 头像：插口① —— 设了 PORTRAIT_TEXTURE 就用贴图，否则用色块占位（角色名写在下面）
	var portrait_holder := Control.new()
	portrait_holder.name = "PortraitHolder"
	portrait_holder.custom_minimum_size = Vector2(UITheme.PORTRAIT_W, UITheme.PORTRAIT_H)   # 竖长条 ✓
	# ⚠️ 必须 SHRINK_BEGIN：普通 Control 在 HBox 里会被拉伸到整行高 ✗ ——
	#   行高由右侧属性列决定，头像就会被拉成竖长条 ✗（真机截图里就是这样，用户指出的「大小不对」之一 ✓）
	portrait_holder.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	row.add_child(portrait_holder)
	portrait_rect = ColorRect.new()
	portrait_rect.name = "PortraitRect"
	portrait_rect.color = UITheme.PORTRAIT_PLACEHOLDER   # 插口① 没给头像图时的占位色块（中性深灰 ✓）
	portrait_rect.anchor_right = 1.0
	portrait_rect.anchor_bottom = 1.0
	portrait_holder.add_child(portrait_rect)
	portrait_tex = TextureRect.new()
	portrait_tex.name = "PortraitTexture"
	portrait_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait_tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	portrait_tex.anchor_right = 1.0
	portrait_tex.anchor_bottom = 1.0
	portrait_tex.texture = UITheme.load_texture(UITheme.PORTRAIT_TEXTURE)
	portrait_holder.add_child(portrait_tex)

	var info := VBoxContainer.new()
	info.name = "UnitInfo"
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 3)
	row.add_child(info)
	unit_name_label = _mk_label("UnitName", "未选中单位", UITheme.TEXT)
	unit_name_label.add_theme_font_size_override("font_size", 15)
	info.add_child(unit_name_label)
	unit_hp_bar = _mk_bar("UnitHpBar", Color(0.85, 0.30, 0.35))
	info.add_child(unit_hp_bar)
	unit_exp_bar = _mk_bar("UnitExpBar", Color(0.45, 0.72, 0.95))
	unit_exp_bar.visible = false
	info.add_child(unit_exp_bar)
	# 属性两栏（参考图红框就是左右两列）—— 用两个 RichTextLabel 并排，比在一个 Label 里排版稳 ✓
	var stats_row := HBoxContainer.new()
	stats_row.name = "UnitStatsRow"
	stats_row.add_theme_constant_override("separation", 14)
	info.add_child(stats_row)
	unit_stat_label = _mk_rich("UnitStats")
	unit_stat_label_l = unit_stat_label
	unit_stat_label_r = _mk_rich("UnitStatsR")
	stats_row.add_child(unit_stat_label_l)
	stats_row.add_child(unit_stat_label_r)

# 左侧日志（屏幕最左、垂直中偏下）
func _build_log() -> void:
	log_panel = LogPanel.new()
	log_panel.name = "LogPanel"
	# 位置 / 尺寸按用户截图（黄框）换算：最左、垂直中偏下、放大 ✓
	log_panel.anchor_left = 0.0
	log_panel.anchor_right = 0.0
	log_panel.anchor_top = 0.5
	log_panel.anchor_bottom = 0.5
	log_panel.offset_left = UITheme.PAD
	log_panel.offset_right = UITheme.PAD + UITheme.LOG_W
	log_panel.offset_top = UITheme.LOG_TOP
	log_panel.offset_bottom = UITheme.LOG_BOTTOM
	add_child(log_panel)

# Boss 血条（第十一刀；节点名与层级**不能改**：自检 W4 走 BossBox/BossBar、BossBox/BossName）
func _build_boss() -> void:
	# ⚠️ BossBox 必须是**普通 Control**，且 BossName / BossBar 是它的**直接子节点** ——
	#   自检 W4 走 `BossBox/BossBar`、`BossBox/BossName` 这两条路径取节点（与旧 tscn 同构），
	#   套一层 VBoxContainer 会让路径失效 ✗（首跑就是这么挂的）
	boss_box = Control.new()
	boss_box.name = "BossBox"
	boss_box.anchor_left = 0.5
	boss_box.anchor_right = 0.5
	boss_box.offset_left = -240.0
	boss_box.offset_right = 240.0
	boss_box.offset_top = UITheme.TOP_H + 8.0
	boss_box.offset_bottom = UITheme.TOP_H + 56.0
	add_child(boss_box)
	var bg := ColorRect.new()
	bg.name = "BossBg"
	bg.color = UITheme.BG
	bg.anchor_right = 1.0
	bg.anchor_bottom = 1.0
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	boss_box.add_child(bg)
	boss_name = _mk_label("BossName", "", UITheme.RED)
	boss_name.anchor_right = 1.0
	boss_name.offset_bottom = 20.0
	boss_box.add_child(boss_name)
	boss_bar = _mk_bar("BossBar", Color(0.85, 0.25, 0.45))
	boss_bar.anchor_right = 1.0
	boss_bar.offset_top = 22.0
	boss_bar.offset_bottom = 40.0
	boss_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	boss_box.add_child(boss_bar)

# 结算文字（胜负提示）
func _build_result() -> void:
	result_label = _mk_label("ResultLabel", "", UITheme.GOLD)
	result_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	result_label.anchor_left = 0.5
	result_label.anchor_right = 0.5
	result_label.anchor_top = 0.5
	result_label.anchor_bottom = 0.5
	result_label.offset_left = -300.0
	result_label.offset_right = 300.0
	result_label.offset_top = -60.0
	result_label.offset_bottom = 60.0
	result_label.add_theme_font_size_override("font_size", 28)
	add_child(result_label)

func _mk_label(n: String, text: String, col: Color) -> Label:
	var lb := Label.new()
	lb.name = n
	lb.text = text
	lb.add_theme_color_override("font_color", col)
	return lb

func _mk_rich(n: String) -> RichTextLabel:
	var rt := RichTextLabel.new()
	rt.name = n
	rt.bbcode_enabled = true
	rt.fit_content = true
	rt.scroll_active = false
	rt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rt.custom_minimum_size = Vector2(0, 66)
	rt.add_theme_font_size_override("normal_font_size", 12)
	return rt

func _mk_bar(n: String, fill: Color) -> ProgressBar:
	var bar := ProgressBar.new()
	bar.name = n
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(0, 12)
	bar.max_value = 100.0
	bar.value = 100.0
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.set_corner_radius_all(3)
	bar.add_theme_stylebox_override("fill", sb)
	return bar

# 按钮：插口② —— 给了图标就用图标+文字，没给就只显示文字
func _mk_button(n: String, text: String, icon_path: String) -> Button:
	var b := Button.new()
	b.name = n
	b.text = text
	var tex := UITheme.load_texture(icon_path)
	if tex != null:
		b.icon = tex
	return b

# ================= 信号回调（格式与旧版逐字一致，自检 R12 依赖）=================

func _on_wave_started(wave_index: int) -> void:
	if wave_label != null:
		wave_label.text = "波次 %d / %d" % [wave_index, WaveManager.TOTAL_WAVES]
	if prep_label != null:
		prep_label.text = "进行中"
	if prep_button != null:
		prep_button.disabled = true

func _on_wave_cleared(wave_index: int) -> void:
	if prep_label != null:
		prep_label.text = "第 %d 波已清空" % wave_index

func _on_prep_tick(seconds_left: float) -> void:
	if prep_label != null:
		prep_label.text = "准备 %d 秒" % int(ceil(seconds_left))
	_refresh_prep_button()   # 【批 3】按钮按「我准备好了没」刷新 ✓

func _on_base_hp_changed(_peer_id: int, current: float, max_hp: float) -> void:
	# 【批 1】基地改成无敌出兵点 ✓ 不再有血条 ✓ → 这份显示**废弃** ✗（信号保留兼容 ✓ 批 5 删 ✓）
	return

# 【批 1】玩家生命值变化 ✓（无上限 ✓ 所以只显示当前值 ✓；低血变红 ✓）
func _on_player_hp_changed(peer_id: int, hp: int) -> void:
	var p := GameManager.get_local_player()
	if p == null or peer_id != p.peer_id:
		return
	if base_label != null:
		base_label.text = "生命 %d" % hp
		base_label.modulate = UITheme.RED if hp <= 20 else UITheme.TEXT

func _on_gold_changed(new_amount: int) -> void:
	_gold_delta = new_amount - _last_gold
	_last_gold = new_amount
	if gold_label != null:
		# 同上：增量内联、非零才显示；文本**仍然包含** `金币 4321`（自检 R12 断言 contains("4321")）✓
		var d := "" if _gold_delta == 0 else (("  +%d" % _gold_delta) if _gold_delta > 0 else ("  %d" % _gold_delta))
		gold_label.text = "金币 %d%s" % [new_amount, d]

# 准备按钮 ✓【批 3 改】不再直接开波 ✗ —— 改成「**我这个玩家准备就绪**」✓
#   单机 = 只有自己 ✓ 点了就开 ✓；多人 = 等所有人 ✓（用户 2026-10-24 规则 ✓）
func _on_prep_pressed() -> void:
	GameManager.set_player_ready()
	# 单机时上面这一下就会开波 ✓；多人时按钮变「等待队友」✓
	_refresh_prep_button()

# 【批 3】准备按钮文案与可用性 ✓
func _refresh_prep_button() -> void:
	if prep_button == null or GameManager.wave_manager == null:
		return
	var wm: WaveManager = GameManager.wave_manager
	var p := GameManager.get_local_player()
	if not wm.in_prep or wm.finished:
		prep_button.disabled = true
		return
	prep_button.disabled = p != null and p.ready_for_next_wave
	prep_button.text = "等待队友…" if (p != null and p.ready_for_next_wave) else "准备（立即开波）"

func _on_exit_pressed() -> void:
	get_tree().quit()

# 【批 6.26】调试：直接加 99999 金币 ✓（用户要求 ✓）
#   走 `GameManager.add_gold` ✓ —— 与正常收入同一条路 ✓（UI 只发命令 ✗ 不直接改数据 ✓）
func _on_debug_gold_add() -> void:
	GameManager.add_gold(99999)
	print("[调试] +99999 金币 → 当前 ", GameManager.gold)

# ================= U1 新增回调 =================

func _on_selection_changed(units: Array) -> void:
	_show_unit(null if units.is_empty() else units[0])

func _on_hero_exp_changed(_prog) -> void:
	_show_unit(_selected)

func _on_hero_leveled_up(_prog) -> void:
	_show_unit(_selected)

func _on_talent_slot_updated(_cards: Array) -> void:
	_show_unit(_selected)

func _on_form_changed(_hero_id: int, _form_id: String, _is_permanent: bool) -> void:
	_show_unit(_selected)

# 把选中单位画进面板（**只读它的 stats 与名字**，不做任何游戏判断）
func _show_unit(u) -> void:
	_selected = u if (u != null and is_instance_valid(u)) else null
	if unit_panel == null:
		return
	if _selected == null:
		unit_name_label.text = "未选中单位"
		unit_stat_label_l.text = "[color=#9aa4b2]点选一个单位查看属性[/color]"
		unit_stat_label_r.text = ""
		unit_hp_bar.value = 0.0
		unit_exp_bar.visible = false
		return
	var nm := _display_name(_selected)
	var lv := 0
	var prog = _selected.get("hero_progress")
	if prog != null:
		lv = int(prog.current_level)
	unit_name_label.text = ("%s  Lv.%d" % [nm, lv]) if lv > 0 else nm
	# 【批 14-A】防御性判空：`_selected` 可能是一个「刚生成、属性还没算完」的单位 ✓
	#   此时 `max_hp` 是 null ✓ → `float(null)` 会抛「Nonexistent 'float' constructor」✗（每局日志里都有一次 ✓ 既有问题 ✓）
	var _raw_mx = _selected.get("max_hp")
	var _raw_cur = _selected.get("current_hp")
	var mx: float = maxf(1.0, float(_raw_mx) if _raw_mx != null else 1.0)
	var cur: float = clampf(float(_raw_cur) if _raw_cur != null else 0.0, 0.0, mx)
	unit_hp_bar.max_value = mx
	unit_hp_bar.value = cur
	if prog != null:
		unit_exp_bar.visible = true
		unit_exp_bar.max_value = maxf(1.0, float(prog.exp_to_next()))
		unit_exp_bar.value = float(prog.current_exp)
	else:
		unit_exp_bar.visible = false
	unit_stat_label_l.text = _stats_bbcode(_selected, 0)
	unit_stat_label_r.text = _stats_bbcode(_selected, 1)

# 只为了**显示**取名字：单位节点的显示名在它自己的数据对象上，节点上没有 ✓
# （纯展示，不参与任何游戏判断 —— UI 零逻辑那条规矩不受影响 ✓）
func _display_name(u) -> String:
	var direct = u.get("unit_name")
	if direct != null and String(direct) != "":
		return String(direct)
	for field in ["hero_progress", "enemy_data", "tower_data", "soldier_data", "base_data"]:
		var d = u.get(field)
		if d == null:
			continue
		if field == "hero_progress":
			var hd = d.get("hero_data")
			if hd != null and String(hd.get("unit_name")) != "":
				return String(hd.get("unit_name"))
		elif String(d.get("unit_name")) != "":
			return String(d.get("unit_name"))
	return String(u.name)

# 两栏属性（col 0 = 左栏，1 = 右栏）：`值` + **绿字增量**（final − base；属性层天生分 base/final ✓）
func _stats_bbcode(u, col: int) -> String:
	var st = u.get("stats")
	if st == null:
		return "[color=#9aa4b2]该单位不吃属性层[/color]"
	var rows: Array = [
		["攻击", StatBlock.StatType.ATTACK, "%.0f"],
		["防御", StatBlock.StatType.DEFENSE, "%.0f"],
		["攻速", StatBlock.StatType.ATTACK_SPEED, "%.2f"],
		["移速", StatBlock.StatType.MOVE_SPEED, "%.0f"],
		["射程", StatBlock.StatType.ATTACK_RANGE, "%.0f"],
		["技能伤害", StatBlock.StatType.SKILL_DAMAGE, "%.0f%%"],
		["冷却缩减", StatBlock.StatType.COOLDOWN_REDUCTION, "%.0f%%"],
	]
	var extra: Array = [
		["力量", StatBlock.StatType.STR, "%.0f"],
		["敏捷", StatBlock.StatType.AGI, "%.0f"],
		["智力", StatBlock.StatType.INT, "%.0f"],
	]
	var out := ""
	if col == 0:
		for i in range(rows.size()):
			var r: Array = rows[i]
			out += _stat_cell(String(r[0]), st, int(r[1]), String(r[2])) + "\n"
	else:
		for r in extra:
			out += _stat_cell(String(r[0]), st, int(r[1]), String(r[2])) + "\n"
	return out

# 一行属性：`标签 最终值  绿色增量`
# ⚠️ 比例型属性（技能伤害 / 冷却缩减）**整条链只有一个尺度**：值、基础值、增量都 ×100 之后再生效 ✓
#   旧实现把 base 先 ×100 再和未 ×100 的 fin 相减 ✗ → 出现 `技能伤害 +10% ++990%` 这种怪数字 ✗
#   另外旧格式串自带 `+`、增量前面又拼一个 `+` ✗ → `++` ✓（两个 bug 叠在一起）
func _stat_cell(label: String, st, stat: int, fmt: String) -> String:
	var is_ratio: bool = stat == StatBlock.StatType.SKILL_DAMAGE or stat == StatBlock.StatType.COOLDOWN_REDUCTION
	var scale := 100.0 if is_ratio else 1.0
	var fin := float(st.get_final(stat)) * scale
	var base := float(st.get_base(stat)) * scale
	var txt := "%s %s" % [label, fmt % fin]
	var d := fin - base
	if absf(d) >= (0.5 if is_ratio else 0.01):
		var dfmt := ("%.0f%%" if is_ratio else fmt)
		txt += "  [color=#7ee081]+%s[/color]" % (dfmt % d)
	return "[color=#e6ecf4]%s[/color]" % txt

# ================= 时钟（表现层：系统时间，每秒刷一次）=================

func _process(delta: float) -> void:
	_clock_accum += delta
	if _clock_accum >= 1.0:
		_clock_accum = 0.0
		_refresh_clock()

func _refresh_clock() -> void:
	if clock_label == null:
		return
	var t := Time.get_time_dict_from_system()
	clock_label.text = "%d:%02d" % [int(t.get("hour", 0)), int(t.get("minute", 0))]

# ================= Boss 血条（原样保留）=================

func _on_boss_spawned(boss) -> void:
	_purge_bosses()
	if not _bosses.has(boss):
		_bosses.append(boss)
	_refresh_boss()

# Boss 掉血（整数位变化才发）。
func _on_boss_hp_changed(boss, _current: float, _max_hp: float) -> void:
	if not _bosses.has(boss):
		_bosses.append(boss)
	_refresh_boss()

func _on_boss_died(boss) -> void:
	_bosses.erase(boss)
	_refresh_boss()

func _purge_bosses() -> void:
	for i in range(_bosses.size() - 1, -1, -1):
		if not is_instance_valid(_bosses[i]):
			_bosses.remove_at(i)

# 当前要显示的那只：列表里第一个还活着的 Boss。
func _current_boss():
	for b in _bosses:
		if not is_instance_valid(b):
			continue
		if b.has_method("is_dead") and b.is_dead():
			continue
		return b
	return null

func _refresh_boss() -> void:
	if boss_box == null:
		return
	var b = _current_boss()
	if b == null:
		boss_box.visible = false
		return
	boss_box.visible = true
	var cur: float = float(b.get("current_hp"))
	var mx: float = maxf(1.0, float(b.get("max_hp")))
	if boss_bar != null:
		boss_bar.max_value = mx
		boss_bar.value = cur
	if boss_name != null:
		boss_name.text = "%s  %d / %d" % [_display_name(b), int(cur), int(mx)]

func _on_game_over() -> void:
	if result_label != null:
		result_label.text = "游戏结束"
		result_label.visible = true

func _on_game_victory() -> void:
	if result_label != null:
		result_label.text = "胜利！"
		result_label.visible = true
