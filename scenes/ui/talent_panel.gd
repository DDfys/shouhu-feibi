# scenes/ui/talent_panel.gd
# 天赋页（第十五刀 U3-b，照参考图3/图4）
#
# 【两页的分工】
#   · 拥有天赋 —— 格数 = **天赋格容量**（`talent_slot.max_slots` ✓ 与 HUD 的「天赋格 0/40」同一口径 ✓）
#   · 天赋池   —— 格数 = **卡池全部**（`pool.all_cards` ✓）→ **随卡池自适应、无上限** ✓（旧版用 unlocked_cards + max_slots 封顶 ✗）
#
# 【四态（参考图3/图4 的视觉）】OWNED 已拥有 ✓｜REMOVED 已收容（移除的卡：效果仍在、不占格 ✓）｜
#   LOCKED 未解锁（在卡池里但没解锁 → 画**红 ⊘** ✓）｜AVAILABLE 已解锁未拥有（暗色 ✓）
#
# 【详情】悬停任意格 → `CardTip`（**与抽卡 5 选一共用同一份** ✓ 参考文档明确要求 ✓）
extends CanvasLayer

# 【U6·用户要求】格子不再写死 96 ✗ —— 基准缩小 30%（68 ✓），实际边长由 `_fit_grid` **按页面均分铺满**决定 ✓
#   「平均铺满页面 + 上下左右留白 + 格子之间也留缝」= 先按基准算出列/行，再把边长拉伸到正好铺满 ✓
const CELL_BASE := 68.0
const GRID_PAD := 14.0        # 网格四周留白 ✓

@onready var tab_container: TabContainer = $WindowPanel/TabContainer
@onready var owned_grid: GridContainer = $WindowPanel/TabContainer/OwnedCenter/OwnedGrid
@onready var pool_grid: GridContainer = $WindowPanel/TabContainer/PoolCenter/PoolGrid
@onready var close_btn = $WindowPanel/CloseBtn

var tip: CardTip = null                 # 共用详情面板（懒建，挂在窗口里 ✓）
var _states: Dictionary = {}            # instance_id -> 状态（自检与详情共用一份口径 ✓）

func _ready() -> void:
	visible = false
	_build_tip()
	refresh_ui()
	_register_layout_panel.call_deferred()
	# 【U9】本窗口一显示，属性面板与技能面板就折叠起来 ✓（关闭时恢复 ✓）
	visibility_changed.connect(_on_visibility_changed)
	EventBus.talent_slot_updated.connect(_on_data_updated)
	tab_container.resized.connect(_on_tab_resized)
	# 【U6】切页后必须重算：**非当前页的容器尺寸是 0** ✗（天赋池那页没显示时量出来是 0 → 格子被压到下限 ✓）
	tab_container.tab_changed.connect(_on_tab_changed)
	close_btn.pressed.connect(_on_close_btn_pressed)
	# 【解耦 · 2026-10-25】开关联走 EventBus ✓（draw_panel 的 T 键 / 「打开天赋」按钮只发请求 ✗ 不再点对点直连本面板 ✗）
	EventBus.ui_overlay_toggle_requested.connect(_on_toggle_requested)

# ---------- UI 编辑模式（U7 方案 C）----------
# 天赋窗口本来就自己会拖（window_panel.gd ✓）→ 这里只把它登记进布局（可缩放 / 可重置 ✓）
func _register_layout_panel() -> void:
	var ui = get_tree().get_first_node_in_group("ui_layout")
	var w := get_node_or_null("WindowPanel") as Control
	if ui != null and w != null:
		# resizable = false ✓（用户拍板：天赋窗口保持原本的可拖动即可，不要缩放/重置 ✓）
		ui.register("talent_panel", w, "天赋页窗口", [], false)

func _build_tip() -> void:
	tip = CardTip.new()
	tip.name = "CardTip"
	tip.visible = false
	add_child(tip)

func _on_visibility_changed() -> void:
	EventBus.ui_overlay_state_changed.emit("talent", visible)

# 【解耦 · 2026-10-25】「打开/关闭天赋页」的请求入口 ✓（谁发都行：T 键 / 按钮 / 将来的快捷栏 ✓ 本面板自己翻转 ✓）
func _on_toggle_requested(panel: String) -> void:
	if panel == "talent":
		visible = not visible

# 同 DrawPanel：被销毁时补发关闭 ✓
func _exit_tree() -> void:
	EventBus.ui_overlay_state_changed.emit("talent", false)

func _on_data_updated(_cards: Array) -> void:
	refresh_ui()

# 页签名（自检用）
func tab_title(i: int) -> String:
	return "" if tab_container == null or i >= tab_container.get_tab_count() else tab_container.get_tab_title(i)

func refresh_ui() -> void:
	_clear_grid(owned_grid)
	_clear_grid(pool_grid)
	_states.clear()

	# ① 拥有天赋：格数 = 天赋格容量（空位也画格 ✓ 参考图3 就是一片空格）
	var capacity: int = GameManager.talent_slot.get_capacity()   # 【解耦 · 2026-10-25】语义访问器 ✓（= max_slots + bonus_slots ✓ 直读 max_slots 会在有加成格时显示错 ✗）
	var owned: Array = GameManager.talent_slot.cards
	for i in range(capacity):
		var c: CardData = owned[i] if i < owned.size() else null
		owned_grid.add_child(create_slot(c, CardTip.STATE_OWNED if c != null else CardTip.STATE_AVAILABLE))

	# ② 天赋池 = **已解锁但未获取** ✓（用户 2026-10-24 明确定义 ✓）
	#   ⚠️ 旧版画的是 `pool.all_cards`（**全部** ✗ 含已拥有 / 已移除 / 未解锁）
	#   → 用户实测「已经抽到的卡还在池子里 ✓ 还能看见」✗ → 现在只画 `STATE_AVAILABLE` ✓
	var pool_cards: Array = []
	for c in GameManager.pool.all_cards:
		if state_of(c) == CardTip.STATE_AVAILABLE:
			pool_cards.append(c)
	for c in pool_cards:
		pool_grid.add_child(create_slot(c, CardTip.STATE_AVAILABLE))

	_refit_grids.call_deferred()

# 一张卡现在的状态（**唯一判定处** ✓ 格子视觉与详情面板共用它）
func state_of(card: CardData) -> int:
	if card == null:
		return CardTip.STATE_AVAILABLE
	for c in GameManager.talent_slot.cards:
		if c != null and c.id == card.id:
			return CardTip.STATE_OWNED
	for c in GameManager.talent_slot.removed_cards:
		if c != null and c.id == card.id:
			return CardTip.STATE_REMOVED
	for c in GameManager.pool.unlocked_cards:
		if c != null and c.id == card.id:
			return CardTip.STATE_AVAILABLE
	return CardTip.STATE_LOCKED

func _clear_grid(grid: GridContainer) -> void:
	for child in grid.get_children():
		grid.remove_child(child)
		child.queue_free()

func _on_tab_resized() -> void:
	_refit_grids.call_deferred()

func _on_tab_changed(_idx: int) -> void:
	_refit_grids.call_deferred()

# 格子尺寸固定，列数取「当前可用宽度放得下的最大值」；整块由 CenterContainer 居中
func _refit_grids() -> void:
	_fit_grid(owned_grid)
	_fit_grid(pool_grid)

func _fit_grid(grid: GridContainer) -> void:
	var count := grid.get_child_count()
	if count <= 0:
		return
	var avail := tab_container.size.x
	if avail <= 0.0:
		return
	# 【U6·用户要求】「格子平均铺满页面 + 四周留白 + 格间距」：
	#   ① 先按**基准边长**（缩小 30% 后的 68）算出能塞下的列数；
	#   ② 再按「宽度」「高度」各算一遍边长，取**较小的那个** → 方块不变形 ✓ 且正好铺满 ✓
	#   ③ 格间距用 UITheme.CELL_GAP（8 ✓）；四周留白由 CenterContainer + GRID_PAD 负责 ✓
	var gap := float(UITheme.CELL_GAP)
	var avail_w: float = maxf(1.0, avail - GRID_PAD * 2.0)
	# 高度取 **TabContainer** 的量 ✗ 不要取 grid 父容器：非当前页时它是 0 ✓（页签栏约 36px + 留白）
	var avail_h: float = maxf(1.0, tab_container.size.y - 44.0 - GRID_PAD * 2.0)
	# 【批 6.30·用户 2026-10-25 纠正】格子**大小必须稳定** ✓ —— 旧版有两处会把它撑大 ✗：
	#   ① `clampi(GRID_COLUMNS, 1, count)` → 只有 2 张卡时**只画 2 列** ✗ → 每格半屏宽 ✗
	#   ② `minf(宽/列, 高/行)` → 2 张卡只有 **1 行** ✗ → 格子 = 整个高度 ✗
	#   实测：天赋池只有老乞丐+萧炎 2 张 → 两张巨图占满整屏 ✗
	#   现在：列数**永远 10 列** ✓ 边长**只按宽度算**且**不超过基准尺寸** ✓ → 数量多少都不变 ✓
	var columns: int = UITheme.GRID_COLUMNS
	var rows := int(ceil(float(count) / float(columns)))
	var side := (avail_w - float(columns - 1) * gap) / float(columns)
	side = minf(side, float(CELL_BASE))          # ← **上限 = 基准尺寸** ✓ 不放大 ✗
	side = maxf(side, 24.0)                      # 下限保护（窗口被拖很小时不至于变负 ✓）
	# ⚠️ 行数超过一屏时**目前会溢出** ✗（翻页待做 ✓ —— 用户已提出 ✓）
	grid.columns = columns
	grid.add_theme_constant_override("h_separation", int(gap))
	grid.add_theme_constant_override("v_separation", int(gap))
	for c in grid.get_children():
		(c as Control).custom_minimum_size = Vector2(side, side)

# 一个格子（U3-b：品质色边框 + 四态 + 红 ⊘ + 悬停详情）
func create_slot(card: CardData = null, state: int = CardTip.STATE_AVAILABLE) -> Control:
	var slot := Panel.new()
	slot.custom_minimum_size = Vector2(CELL_BASE, CELL_BASE)   # 基准值；铺满时由 _fit_grid 统一改写 ✓
	slot.mouse_filter = Control.MOUSE_FILTER_STOP      # 要收 hover / 点击 ✓
	var sb := StyleBoxFlat.new()
	sb.bg_color = UITheme.BG if state == CardTip.STATE_LOCKED else UITheme.BG_SOLID
	sb.border_color = UITheme.rarity_color(int(card.rarity)) if card != null else UITheme.EMPTY_BORDER
	sb.set_border_width_all(2 if card != null else 1)
	sb.set_corner_radius_all(4)
	slot.add_theme_stylebox_override("panel", sb)
	_states[slot.get_instance_id()] = state

	if card != null and state != CardTip.STATE_LOCKED:
		if card.icon != null:
			var tex := TextureRect.new()
			tex.texture = card.icon
			tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			tex.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
			slot.add_child(tex)
		else:
			var ph := ColorRect.new()
			ph.color = UITheme.rarity_color(int(card.rarity)) * Color(1, 1, 1, 0.22)
			ph.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			ph.mouse_filter = Control.MOUSE_FILTER_IGNORE
			slot.add_child(ph)
		if state == CardTip.STATE_REMOVED:
			slot.add_child(_mk_overlay("收容", UITheme.TEXT_DIM, 14))
	else:
		# 未解锁 / 空位：画**红 ⊘**（参考图3/图4 的红圈禁止符号 ✓）
		var col := UITheme.RED if state == CardTip.STATE_LOCKED else UITheme.BORDER_SOFT
		slot.add_child(_mk_overlay(UITheme.BAN_GLYPH, col, 34))

	if card != null:
		slot.mouse_entered.connect(_on_slot_hover.bind(card, slot))
		slot.mouse_exited.connect(_on_slot_unhover)
		slot.gui_input.connect(_on_slot_clicked.bind(card))
	return slot

func _mk_overlay(text: String, col: Color, size: int) -> Label:
	var lb := Label.new()
	lb.text = text
	lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb.add_theme_font_size_override("font_size", size)
	lb.add_theme_color_override("font_color", col)
	lb.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lb

# 悬停 → **共用**详情面板（与抽卡 5 选一同一份实现 ✓）
func _on_slot_hover(card: CardData, slot: Control) -> void:
	# 【U9·用户拍板】**未解锁的天赋不弹详情** ✓（看不到的就不剧透 ✓）
	if tip == null:
		return
	if state_of(card) == CardTip.STATE_LOCKED:
		tip.hide_tip()
		return
	tip.show_for(card, slot, state_of(card))

func _on_slot_unhover() -> void:
	if tip != null:
		tip.hide_tip()

func _on_slot_clicked(event: InputEvent, card: CardData) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		print("[天赋页] 点击：%s（%s）" % [card.card_name, card.id])

func _on_close_btn_pressed() -> void:
	visible = false
