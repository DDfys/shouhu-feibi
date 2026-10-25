# addons/unit_editor/plugin.gd
# 单位编辑器（第十六刀批 7 / 批 7-B：**改成独立窗口** ✓ 用户反馈侧栏太小 ✗）
#
# 【照抄老项目那套窗口写法】老项目 `godot_ai/mcp_dock.gd` 里就是这么做设置窗口的 ✓：
#   · `Window.new()` + `title` + `min_size`（**乘 `EditorInterface.get_editor_scale()`** ✓ 高分屏才不糊 ✓）
#   · 挂在**自己身上**（`add_child` ✓ 不往 `get_tree().root` 塞 ✗）
#   · `close_requested` 接一个回调（只隐藏 ✓ 不销毁 ✓ 下次开得快 ✓）
#   · **尺寸在 `popup_centered()` 时给** ✓ —— 老项目注释原话：「隐藏时设 `.size` 不一定生效」✓
#
# 【入口】顶栏工具条一颗按钮 ✓ + Project → Tools 菜单一项 ✓（两条路都能开 ✓）
@tool
extends EditorPlugin

const PanelScript := preload("res://addons/unit_editor/unit_editor_panel.gd")

const WIN_SIZE := Vector2(980, 660)     # 窗口默认大小（会乘编辑器缩放 ✓）

var _button: Button = null
var _window: Window = null
var _panel: Control = null

func _enter_tree() -> void:
	_button = Button.new()
	_button.text = "单位编辑器"
	_button.tooltip_text = "打开单位编辑器窗口（编辑 data/units 里的白板 ✓）"
	_button.pressed.connect(_open)
	add_control_to_container(EditorPlugin.CONTAINER_TOOLBAR, _button)
	add_tool_menu_item("单位编辑器…", _open)
	_build_window()

func _exit_tree() -> void:
	remove_tool_menu_item("单位编辑器…")
	if _button != null:
		remove_control_from_container(EditorPlugin.CONTAINER_TOOLBAR, _button)
		_button.queue_free()
		_button = null
	if _window != null:
		_window.queue_free()
		_window = null

func _build_window() -> void:
	_window = Window.new()
	_window.title = "单位编辑器"
	_window.min_size = Vector2i(Vector2(720, 480) * EditorInterface.get_editor_scale())
	_window.visible = false
	_window.close_requested.connect(func(): _window.hide())   # 只隐藏 ✓ 不销毁 ✓
	add_child(_window)
	_panel = PanelScript.new()
	_panel.name = "UnitEditor"
	_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)   # Window 不是容器 ✗ 必须自己铺满 ✓
	_window.add_child(_panel)

func _open() -> void:
	if _window == null:
# ⚠️ 尺寸必须在**弹出时**给 ✓（老项目注释：「隐藏时设 .size 不一定生效」✓）
		_build_window()
	_window.popup_centered(Vector2i(WIN_SIZE * EditorInterface.get_editor_scale()))
