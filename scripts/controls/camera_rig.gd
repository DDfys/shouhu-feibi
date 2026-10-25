# scripts/controls/camera_rig.gd
# 相机：方向键平移 + 鼠标边缘滚动 + 中键拖拽 + 滚轮缩放 + 边界夹紧。
# 参考 war3 / 红警3 的 RTS 视角操作；本项目 **WASD 不用**（DESIGN「操作框架」里留空，别顺手加）。
class_name CameraRig
extends Camera2D

# 方向键 action —— 运行时注册，不写 project.godot 的 [input] 段
const ACTION_KEYS := {
	"cam_left": KEY_LEFT,
	"cam_right": KEY_RIGHT,
	"cam_up": KEY_UP,
	"cam_down": KEY_DOWN,
}

@export var pan_speed: float = 600.0        # 方向键 / 边缘滚动速度（世界像素/秒）
@export var edge_margin: float = 24.0       # 鼠标进入距屏幕边缘这么多像素内就触发边缘滚动
@export var edge_scroll_enabled: bool = true
@export var zoom_min: float = 0.5
@export var zoom_max: float = 3.0
@export var zoom_step: float = 1.1
# 相机边界（**兜底值**）。场景里有 GameMap 时会被它的 world_bounds 覆盖，见 _ready。
@export var bounds: Rect2 = Rect2(-1200, -800, 2400, 1600)

var _dragging := false

func _ready() -> void:
	for a in ACTION_KEYS:
		_ensure_key_action(a, ACTION_KEYS[a])
	make_current()
	# 【第十刀】有 GameMap 就用它的 world_bounds，没有就用上面 @export 的兜底值（测试场景没有地图）。
	# 为什么等一帧：同层兄弟的 _ready 顺序 = 场景里的顺序，GameMap 若排在相机之后，
	# 此刻它还没进树；等一帧一定拿得到（hero_stats_panel._ready 是同款处理）。
	await get_tree().process_frame
	var map = get_tree().get_first_node_in_group("game_map")
	if map != null:
		bounds = map.bounds()
		_clamp_to_bounds()

func _ensure_key_action(action: String, key: int) -> void:
	# 先 has_action 判重，避免重复添加
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.physical_keycode = key
	InputMap.action_add_event(action, ev)

func _process(delta: float) -> void:
	var dir := Vector2.ZERO

	# 1) 方向键
	dir += Vector2(
		Input.get_action_strength("cam_right") - Input.get_action_strength("cam_left"),
		Input.get_action_strength("cam_down") - Input.get_action_strength("cam_up")
	)

	# 2) 鼠标边缘滚动。
	#    必须判 has_focus()：headless、窗口失焦、鼠标移出窗口时 get_mouse_position() 常返回 (0,0)，
	#    正好落在左上边缘，不判焦点相机会自己一路往左上飘走。
	if edge_scroll_enabled and get_window().has_focus():
		dir += edge_scroll_direction(get_viewport().get_mouse_position())

	if dir != Vector2.ZERO:
		# 除以 zoom：放大了也别让屏幕上的拖拽感觉变快
		position += dir.normalized() * pan_speed * delta / zoom.x
		_clamp_to_bounds()

# 纯函数：给定鼠标位置返回边缘滚动方向（每轴 -1/0/1）。
# 抽成纯函数是为了自检能直接调它，不依赖真实鼠标。
func edge_scroll_direction(mouse: Vector2) -> Vector2:
	var vp := get_viewport_rect().size
	var d := Vector2.ZERO
	if mouse.x <= edge_margin:
		d.x -= 1.0
	elif mouse.x >= vp.x - edge_margin:
		d.x += 1.0
	if mouse.y <= edge_margin:
		d.y -= 1.0
	elif mouse.y >= vp.y - edge_margin:
		d.y += 1.0
	return d

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_MIDDLE:
			_dragging = event.pressed
			get_viewport().set_input_as_handled()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_apply_zoom(zoom_step)
			get_viewport().set_input_as_handled()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_apply_zoom(1.0 / zoom_step)
			get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and _dragging:
		# 中键拖拽：鼠标往右拖，视野往左走（拖地图的感觉）
		position -= event.relative / zoom.x
		_clamp_to_bounds()
		get_viewport().set_input_as_handled()

func _apply_zoom(factor: float) -> void:
	var z := clampf(zoom.x * factor, zoom_min, zoom_max)
	zoom = Vector2(z, z)

func _clamp_to_bounds() -> void:
	position.x = clampf(position.x, bounds.position.x, bounds.position.x + bounds.size.x)
	position.y = clampf(position.y, bounds.position.y, bounds.position.y + bounds.size.y)
