# scenes/ui/draw_panel.gd
# 抽卡面板。**只负责展示 + 接收输入 + 阶段守卫**。
# 费用判定与扣钱全在 GameManager.try_draw()（ARCHITECTURE 第三章：UI 不碰核心逻辑）。
extends Control

# 抽卡 / 刷新的状态守卫：
#   IDLE     —— 没有候选：只能「抽卡」，刷新不可用
#   CHOOSING —— 有候选：只能「刷新」，抽卡不可用
# 两者**必须互斥**：否则待抽状态下用 500 的刷新就能拿到一批候选，比 1000 的抽卡便宜一半，
# 玩家只会用刷新"抽卡"；而且 IDLE 下重复点抽卡会把旧候选白丢、钱白扣。
enum DrawState { IDLE, CHOOSING }

@onready var gold_label: Label = $GoldLabel
@onready var talent_label: Label = $TalentLabel
@onready var card_container: HBoxContainer = $CardContainer
@onready var draw_button: Button = $DrawButton
@onready var refresh_button: Button = $RefreshButton
@export var talent_panel: CanvasLayer  # 用来接收天赋面板的引用

# 【U5·用户拍板】抽卡 5 选一**没有详情浮窗** —— 卡面自己就把详情显示全了 ✓（参考老项目 ✓）
#   （保留一个同名成员便于自检断言「这里确实没有浮窗」✓ 永远是 null ✓）
var tip = null

var _state: DrawState = DrawState.IDLE

func _ready() -> void:
	# 按钮文案也从常量拼，避免 .tscn 里再存一份费用
	draw_button.text = "抽卡 (%d金币)" % Economy.DRAW_COST
	# 【批 34-S】有免费次数时显示次数 ✓（用户表：每回合+1刷新次数 ✓）
	refresh_button.text = _refresh_button_text()

	update_ui()
	# 【U4·用户拍板】左上角不再显示信息（金币在顶栏 ✓ 天赋格数在天赋页 ✓）——
	#   标签仍照常更新（自检可能读它的 text ✓）只是不显示 ✓
	gold_label.visible = false
	talent_label.visible = false
	_set_draft_visible(false)   # 【U4】开机时不在选卡 → 草稿区不显示（只留「抽卡」入口 ✓）
	_register_layout_panel.call_deferred()

	# 【U3】测试用按钮（进化 / 移除）已从场景里拿掉（参考文档的 5 选一界面没有它们 ✓）。
	#   处理函数 `_on_test_evolve_pressed` / `_on_test_remove_pressed` 保留在文件末尾 ——
	#   要手动测卡片进化/移除时，在 .tscn 里加一个按钮接上它即可 ✓
	var hide_btn := get_node_or_null("HideButton")
	if hide_btn != null:
		hide_btn.pressed.connect(_on_hide_pressed)

	# TalentButton **不在 draw_panel.tscn 里** —— 它由 main.tscn 挂到本面板下。
	# 单独实例化本场景（自检 / 预览）时它是空的，所以必须判空；硬连会报 null instance 并
	# 让 _ready 后半段（draw/refresh 连接、EventBus 订阅）全部不执行。
	var talent_btn := get_node_or_null("TalentButton")
	if talent_btn != null:
		talent_btn.pressed.connect(_on_talent_button_pressed)
	draw_button.pressed.connect(_on_draw_button_pressed)
	refresh_button.pressed.connect(_on_refresh_pressed)

	# 监听EventBus信号，实现数据驱动UI
	EventBus.gold_changed.connect(_on_gold_changed)
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)

# ---------- 状态机 ----------

func is_choosing() -> bool:
	return _state == DrawState.CHOOSING

func _set_state(s: DrawState) -> void:
	_state = s
	_update_button_state()

# 刷新界面
func update_ui() -> void:
	gold_label.text = "金币: " + str(GameManager.gold)
	talent_label.text = "天赋格: " + GameManager.talent_slot.get_talent_status()
	_update_button_state()

# 金币变动时刷新
func _on_gold_changed(new_amount: int) -> void:
	gold_label.text = "金币: " + str(new_amount)
	_update_button_state()

# 天赋格变动时刷新
func _on_talent_slot_updated(_cards: Array) -> void:
	talent_label.text = "天赋格: " + GameManager.talent_slot.get_talent_status()

# 按钮状态：阶段不对 或 钱不够 → 禁用。两个按钮**不可能同时可用**。
func _update_button_state() -> void:
	var gold_now: int = GameManager.gold
	# ⚠️ **不要用 `_state != IDLE` 禁用抽卡按钮** ✗ —— 用户报「抽卡后点隐藏就再也打不开」✗：
	#   抽完卡状态是 CHOOSING ✓ 按钮被禁用 ✓ → 下面 `_on_draw_button_pressed` 里那段
	#   「已有候选 → 重新打开（不再扣钱）」的代码**永远执行不到** ✗
	#   → 只有「空闲且钱不够」才禁用 ✓；选卡中（CHOOSING）必须**可点**（免费重开 ✓）
	draw_button.disabled = _state == DrawState.IDLE and gold_now < Economy.DRAW_COST
	# 【批 34-S】有免费次数时**不需要金币** ✓
	refresh_button.disabled = _state != DrawState.CHOOSING or (GameManager.free_refresh_count() <= 0 and gold_now < Economy.REFRESH_COST)
	refresh_button.text = _refresh_button_text()
	# 【U4·用户拍板】刷新 / 隐藏 / 候选卡**只在抽卡 5 选 1 界面出现** ✓ 不常驻显示 ✓（照老项目）
	#   没在选卡时：只留「抽卡」入口按钮 ✓
	if _state != DrawState.CHOOSING:
		_set_draft_visible(false)

# ---------- 抽卡 / 刷新 / 选卡 ----------

func _on_draw_button_pressed() -> void:
	if _state != DrawState.IDLE:
		# 【U3】已经有候选 → 说明玩家之前按了「隐藏」把它收起来了：这次点抽卡 = **重新打开** ✓
		#   不能再抽一次（旧候选白丢、钱白扣 ✗）—— 候选还在 card_container 里没动过 ✓
		_set_draft_visible(true)
		return
	var cards := GameManager.try_draw(Economy.DRAW_COST)
	if cards.is_empty():
		print("金币不足或卡池为空，无法抽卡")
		return
	_show_candidates(cards)
	_set_draft_visible(true)
	_set_state(DrawState.CHOOSING)

# 【批 34-S】刷新按钮文案 ✓（有免费次数 → 「刷新 (免费 xN)」✓）
func _refresh_button_text() -> String:
	var n := GameManager.free_refresh_count()
	if n > 0:
		return "刷新 (免费 x%d)" % n
	return "刷新 (%d金币)" % Economy.REFRESH_COST

func _on_refresh_pressed() -> void:
	if _state != DrawState.CHOOSING:
		return   # 守卫：没有候选时不能刷新，否则等于用 500 块抽卡
	# 【批 34-S】走核心入口 ✓（免费次数优先 ✓ UI 不判断扣费逻辑 ✗）
	var cards := GameManager.try_refresh(Economy.REFRESH_COST)
	if cards.is_empty():
		print("金币不足或卡池为空，无法刷新")
		return
	_show_candidates(cards)
	_set_draft_visible(true)
	_set_state(DrawState.CHOOSING)   # 重掷之后**留在** CHOOSING

# 点击某一张卡，放入天赋格
func _on_card_clicked(card: CardData) -> void:
	if _state != DrawState.CHOOSING:
		return
	# 【批 34-F】走核心入口 ✓（UI 不碰解锁逻辑 ✗）—— 会记录曾拥有 ✓ 并触发解锁重评估 ✓
	if GameManager.grant_card(card):
		# 添加成功后，检查是否有新卡满足解锁条件
		GameManager.pool.check_unlocks(GameManager.talent_slot)
		_set_draft_visible(false)   # 选完了 → 收起草稿区（刷新/隐藏/候选一起收 ✓ 只留「抽卡」✓）
		# **必须延后**：被点的那张卡就是候选项之一，在这里同步摘除它 = 控件在处理自己的点击时离开场景树，
		# Viewport 会丢掉「这次点击已被 GUI 处理」的标记，抬起漏进 _unhandled_input，
		# 在世界里触发一次幽灵框选 / 取消选中（真机反馈：抽卡后单位取消选中）。
		_clear_candidates.call_deferred()
		_set_state(DrawState.IDLE)   # 入格成功 → 回到 IDLE（状态立刻改，按钮下一帧才消失）
	else:
		# 入格失败（天赋格满）→ 留在 CHOOSING，候选不丢，玩家可以继续点别的
		print("天赋格已满，无法放入！")

# 5 选一：每张候选做成一张**卡**（U3，照参考图2）：
#   品质色边框 + 顶部大图（CardData.icon，没图用色块占位）+ 卡名 + 品质字母 + 标签行 + 效果文本 ✓
# ⚠️ **卡根节点必须是 Button** —— 自检 `var q_card: Button = card_container.get_child(0)` 是强类型取 ✗，
#   而且点卡入格走的就是按钮的 pressed ✓（卡内部的子节点一律 MOUSE_FILTER_IGNORE，别抢点击 ✓）
func _show_candidates(cards: Array) -> void:
	_clear_candidates()
	_set_draft_visible(true)   # 「显示候选」自己负责把草稿区打开 ✓（别依赖调用方顺序 ✓）
	for card in cards:
		card_container.add_child(_make_card(card))

# 造一张候选卡（返回 Button；测试与真机都用它 ✓）
func _make_card(card: CardData) -> Button:
	var btn := Button.new()
	btn.custom_minimum_size = Vector2(UITheme.CARD_W, UITheme.CARD_H)
	btn.name = "Card_" + card.id
	var rarity: int = int(card.rarity)
	btn.add_theme_stylebox_override("normal", UITheme.card_border(rarity))
	btn.add_theme_stylebox_override("hover", UITheme.card_border(rarity, 4))
	btn.add_theme_stylebox_override("pressed", UITheme.card_border(rarity, 4))
	btn.pressed.connect(_on_card_clicked.bind(card))
	# 【U5·用户拍板】抽卡 5 选一**不做悬停详情** —— 卡面本身就把详情显示全了 ✓（参考老项目 ✓）
	var col := VBoxContainer.new()
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	col.add_theme_constant_override("separation", 4)
	btn.add_child(col)
	# 卡面大图（插口③：CardData.icon；没图 → 色块占位，并在下面写卡名，不会认不出）
	if card.icon != null:
		var tex := TextureRect.new()
		tex.texture = card.icon
		tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tex.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		tex.custom_minimum_size = Vector2(0, UITheme.CARD_FACE_H)
		tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(tex)
	else:
		var ph := ColorRect.new()
		ph.color = UITheme.rarity_color(rarity) * Color(1, 1, 1, 0.25)
		ph.custom_minimum_size = Vector2(0, UITheme.CARD_FACE_H)
		ph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		col.add_child(ph)
	col.add_child(_mk_card_label(card.card_name, 16, UITheme.rarity_color(rarity)))
	col.add_child(_mk_card_label(UITheme.rarity_name(rarity), 14, UITheme.TEXT))
	col.add_child(_mk_card_label(_tag_text(card), 12, UITheme.TEXT_DIM))
	var desc := _mk_card_label(card.effect_text, 12, UITheme.TEXT)
	desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	desc.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	col.add_child(desc)
	return btn

func _mk_card_label(text: String, size: int, col: Color) -> Label:
	var lb := Label.new()
	lb.text = text
	lb.add_theme_font_size_override("font_size", size)
	lb.add_theme_color_override("font_color", col)
	lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lb

# 标签行（参考图2 的「入口 / 双属性 / RWBY」那一行）：我们有系列 + 「不占天赋格」
func _tag_text(card: CardData) -> String:
	var parts: Array = []
	if card.series != null:
		parts.append(card.series.series_name)
	else:
		parts.append("无系列")
	if not card.is_occupying:
		parts.append("不占天赋格")
	return " / ".join(parts)

# 只读入口（自检用）：第 i 张候选卡 / 它的品质边框色
func card_button(i: int) -> Button:
	if i < 0 or i >= card_container.get_child_count():
		return null
	return card_container.get_child(i) as Button

func card_border_color(i: int) -> Color:
	var b := card_button(i)
	if b == null:
		return Color.BLACK
	var sb := b.get_theme_stylebox("normal")
	return sb.border_color if sb is StyleBoxFlat else Color.BLACK

# 隐藏（参考图2 下方的「隐藏」按钮）：**只是收起「草稿区」**（候选卡 + 刷新 + 隐藏），
#   不丢候选、不选卡 ✓ —— ⚠️ **不能隐藏整个面板**：那样连「抽卡」入口按钮一起藏掉了，玩家再也叫不回来 ✗
#   再点「抽卡」会重新打开同一批候选，**不会二次扣钱** ✓（见 _on_draw_button_pressed）
func _on_hide_pressed() -> void:
	_set_draft_visible(false)

func _set_draft_visible(v: bool) -> void:
	if card_container.visible == v:
		return                      # 没变化就别重复发信号 ✓
	card_container.visible = v
	refresh_button.visible = v
	var hide_btn := get_node_or_null("HideButton")
	if hide_btn != null:
		hide_btn.visible = v
	# 【U9】5 选 1 一出现，属性面板与技能面板折叠起来 ✓（选完收起 → 恢复 ✓）
	EventBus.ui_overlay_state_changed.emit("draw", v)

# 草稿区是否开着（自检用）
func draft_visible() -> bool:
	return card_container.visible

# 先 remove_child 再 queue_free：queue_free 是**延迟**释放，
# 不摘掉的话本帧内 get_child_count() 仍是旧数量，状态统计会错。
# 注意：调用方若正处在「被点的那张卡自己的信号处理中」，**必须用 call_deferred 调本函数** ——
# 见 _on_card_clicked 里的说明。
# ---------- UI 编辑模式（U7 方案 C）----------
# 本面板的根是**全屏** Control ✗（拖着它没意义 ✓）→ 注册的是「卡排」这一块 ✓，
# 三个按钮（抽卡/刷新/隐藏）作为 extras **跟着一起走** ✓（相对关系不变 ✓）
func _register_layout_panel() -> void:
	var ui = get_tree().get_first_node_in_group("ui_layout")
	if ui == null:
		return
	var extras: Array = [draw_button, refresh_button, get_node_or_null("HideButton")]
	ui.register("draw_panel", card_container, "抽卡 5 选一", extras)

# ⚠️ 万一在「开着」的状态下被销毁（自检 / 切场景 ✓）→ 补发关闭 ✓ 否则属性面板与指令区会一直折叠着 ✗
func _exit_tree() -> void:
	if card_container != null and card_container.visible:
		EventBus.ui_overlay_state_changed.emit("draw", false)

func _clear_candidates() -> void:
	for child in card_container.get_children():
		card_container.remove_child(child)
		child.queue_free()

# ---------- 测试用按钮（进化 / 移除）----------

func _on_test_evolve_pressed() -> void:
	var yandi_card = load("res://data/cards/test_yandi.tres") as CardData
	if yandi_card == null:
		print("找不到炎帝的卡片文件！")
		return
	# 尝试把天赋格里的萧炎进化为炎帝
	GameManager.talent_slot.evolve_card("xiaoyan", yandi_card)

func _on_test_remove_pressed() -> void:
	# 在天赋格里找萧炎，找到就移除
	for card in GameManager.talent_slot.cards:
		if card.id == "xiaoyan":
			GameManager.talent_slot.remove_card(card)
			return
	print("天赋格里没有萧炎，无法测试移除")

# ---------- 天赋面板开关 ----------

# 监听键盘按键（T键）
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_T:
		_toggle_talent_panel()

# 点击按钮打开窗口
func _on_talent_button_pressed() -> void:
	_toggle_talent_panel()

# 切换天赋面板显示（居中弹出，整体显隐）
func _toggle_talent_panel() -> void:
	if talent_panel:
		talent_panel.visible = !talent_panel.visible
