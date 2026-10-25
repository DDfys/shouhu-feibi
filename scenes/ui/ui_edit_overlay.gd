# scenes/ui/ui_edit_overlay.gd
# 【编辑模式的覆盖层】方案 C：画框 + 拖动 + 缩放手柄 + 保存/重置/关闭
#
# 关键点：
#   · 自己是一个 **高 layer 的 CanvasLayer**（100 ✓）→ 能盖在所有面板之上 ✓
#   · 位置用面板的 `get_global_rect()` ✓（各面板分散在不同 CanvasLayer，但都没有自定义变换 → 画布坐标对齐 ✓）
#   · 全屏**输入拦截层**在最底下 ✓：编辑时鼠标不再漏给世界（不下令 / 不框选 ✓）
#   · 键盘类 `_unhandled_input` 由 UILayout 把自己移到最后一个子节点来保证**先收到** ✓
extends CanvasLayer

const HANDLE := 18.0        # 右下角缩放手柄边长
const BAR_H := 40.0

var _layout = null
var _block := Control.new()
var _frames: Dictionary = {}    # id -> Control（外框）
var _labels: Dictionary = {}    # id -> Label
var _bar: PanelContainer = null
var _dragging := ""            # 正在拖的面板 id
var _drag_resize := false
var _drag_start_size := Vector2.ZERO
var _drag_start_rect := Rect2()
var _drag_accum := Vector2.ZERO      # 拖动中的累计位移（事件 relative 累加 ✓ 合成事件也能驱动 ✓）

func setup(layout) -> void:
	_layout = layout
	layer = 100
	visible = false
	# 输入拦截层（铺满 ✓ 吃鼠标 ✓）——放在最前，框与手柄在它上面 ✓
	_block.name = "EditBlocker"
	_block.mouse_filter = Control.MOUSE_FILTER_STOP
	_block.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_block)
	_build_bar()

func _build_bar() -> void:
	_bar = PanelContainer.new()
	_bar.name = "EditBar"
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.075, 0.09, 0.115, 0.97)
	sb.border_color = Color(0.30, 0.40, 0.50, 0.85)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 8.0
	sb.content_margin_bottom = 8.0
	_bar.add_theme_stylebox_override("panel", sb)
	_bar.anchor_left = 0.5
	_bar.anchor_right = 0.5
	_bar.offset_left = -230.0
	_bar.offset_right = 230.0
	# 摆在**顶栏下方**：顶栏本身也是可编辑块 ✓ 操作条压在它上面会挡住它的框 ✗
	_bar.offset_top = UITheme.TOP_H + 8.0
	_bar.offset_bottom = UITheme.TOP_H + 8.0 + BAR_H
	add_child(_bar)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	_bar.add_child(row)
	var title := Label.new()
	title.text = "编辑模式：拖动面板移动 · 拖右下角缩放（自由微调，无吸附）"
	title.add_theme_font_size_override("font_size", 14)
	row.add_child(title)
	_add_bar_button(row, "保存", _on_save)
	_add_bar_button(row, "重置", _on_reset)
	_add_bar_button(row, "关闭", _on_close)

func _add_bar_button(row: HBoxContainer, text: String, cb: Callable) -> void:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	row.add_child(b)

# ---------- 开关 ----------

func set_editing(on: bool) -> void:
	visible = on
	_dragging = ""
	if on:
		_rebuild_frames()
	else:
		_clear_frames()

func _clear_frames() -> void:
	for id in _frames.keys():
		var f = _frames[id]
		if is_instance_valid(f):
			f.queue_free()
	_frames.clear()
	_labels.clear()

func _rebuild_frames() -> void:
	_clear_frames()
	if _layout == null:
		return
	for id in _layout.ids():
		var id_s := String(id)
		var frame := Control.new()
		frame.name = "EditFrame_" + id_s
		frame.mouse_filter = Control.MOUSE_FILTER_STOP
		frame.set_meta("panel_id", id_s)
		add_child(frame)
		# 外框（半透明描边 + 极淡底 ✓ 看得见面板内容又知道框在哪 ✓）
		var border := Panel.new()
		border.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		border.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.2, 0.75, 1.0, 0.08)
		sb.border_color = Color(0.31, 0.76, 0.97, 0.95)
		sb.set_border_width_all(2)
		border.add_theme_stylebox_override("panel", sb)
		frame.add_child(border)
		# 面板名标签
		var lb := Label.new()
		lb.text = id_s + "（" + _layout.label_of(id_s) + "）"
		lb.add_theme_font_size_override("font_size", 13)
		lb.add_theme_color_override("font_color", Color(0.66, 0.88, 1.0))
		lb.position = Vector2(2, -18)
		lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		frame.add_child(lb)
		# 缩放手柄（右下角）—— ⚠️ **必须是普通 `Control`** ✗ 不能用 Button：
		#   Button 只在**抬起**时给一次 `pressed` ✓，拖动过程中的鼠标移动它不给你 ✗
		#   → 首版手柄按了没反应就是这么来的 ✓；改成 Control + 自己处理按下/移动/抬起 ✓
		if _layout.is_resizable(id_s):
			var h := Panel.new()
			h.name = "ResizeHandle"
			h.custom_minimum_size = Vector2(HANDLE, HANDLE)
			h.anchor_left = 1.0
			h.anchor_top = 1.0
			h.anchor_right = 1.0
			h.anchor_bottom = 1.0
			h.offset_left = -HANDLE
			h.offset_top = -HANDLE
			var hsb := StyleBoxFlat.new()
			hsb.bg_color = Color(0.31, 0.76, 0.97, 0.85)
			hsb.set_corner_radius_all(3)
			h.add_theme_stylebox_override("panel", hsb)
			h.mouse_filter = Control.MOUSE_FILTER_STOP
			h.gui_input.connect(_on_handle_input.bind(id_s))
			frame.add_child(h)
		frame.gui_input.connect(_on_frame_input.bind(id_s))
		_frames[id_s] = frame
		_labels[id_s] = lb
	_refresh_frames()
	print("[UIEditOverlay] 编辑框已建：", _frames.keys())

# 每帧对齐（拖动时面板在动 ✓ 框要跟着 ✓）
func _process(_d: float) -> void:
	if visible:
		_refresh_frames()

func _refresh_frames() -> void:
	if _layout == null:
		return
	for id in _frames.keys():
		var f: Control = _frames[id]
		if not is_instance_valid(f):
			continue
		var r: Rect2 = _layout.rect_of(String(id))
		f.global_position = r.position
		f.size = r.size

# ---------- 输入 ----------

func _on_frame_input(event: InputEvent, id: String) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_begin_drag(id, false)
		else:
			_end_drag()
		return
	if event is InputEventMouseMotion and _dragging == id and not _drag_resize:
		# 自由微调是**默认**操作（用户拍板：取消 8px 吸附 ✓）
		# ⚠️ 用**事件自己的 relative 累加** ✗ 不读全局鼠标位置：后者合成事件驱动不了（自检/截图都用不了 ✓）
		_drag_accum += (event as InputEventMouseMotion).relative
		_layout.apply_rect(id, Rect2(_drag_start_rect.position + _drag_accum, _drag_start_rect.size))

# 手柄：按下记起点 → 移动改尺寸 → 抬起结束（全程自己处理 ✓）
func _on_handle_input(event: InputEvent, id: String) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_begin_drag(id, true)
		else:
			_end_drag()
		return
	if event is InputEventMouseMotion and _dragging == id and _drag_resize:
		_drag_accum += (event as InputEventMouseMotion).relative
		_layout.resize_to(id, _drag_start_size + _drag_accum, false)

func _begin_drag(id: String, resize: bool) -> void:
	_dragging = id
	_drag_resize = resize
	_drag_accum = Vector2.ZERO
	_drag_start_rect = _layout.rect_of(id)
	_drag_start_size = _drag_start_rect.size

func _end_drag() -> void:
	_dragging = ""
	_drag_resize = false

func _on_save() -> void:
	if _layout != null:
		_layout.save()

func _on_reset() -> void:
	if _layout != null:
		_layout.reset()

func _on_close() -> void:
	EventBus.ui_edit_mode_requested.emit(false)

# Esc 关闭；编辑模式下把其它输入一并吞掉（不下令 / 不框选 / 不放技能 ✓）
func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventKey and (event as InputEventKey).pressed and (event as InputEventKey).keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_on_close()
		return
	if event is InputEventMouseButton or event is InputEventMouseMotion or event is InputEventKey:
		get_viewport().set_input_as_handled()
