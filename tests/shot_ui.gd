# tests/shot_ui.gd
# 【开发工具】把当前视口存成 PNG，供 agent 自己核对 UI 布局（不进游戏逻辑、不被自检引用 ✓）
# 用法：godot --path <项目> res://tests/shot_ui.tscn   （**不要 --headless**：headless 不渲染 ✓）
extends Node

@export var wait_frames := 150      # 等约 2.5 秒：让 HUD / 面板都排好版
@export var scene_path := "res://scenes/main.tscn"
@export var select_hero := true     # 截图时自动选中一个英雄：这样属性面板 / 技能栏才有内容 ✓
@export var select_base := false    # 选中基地：看生产按钮（三种兵 ✓）
@export var shot_kind := "main"     # "main"（游戏主界面）| "talent"（天赋页 + 悬停详情 ✓）
@export var out_path := "res://tests/ui_shot.png"

var _left := 0

func _ready() -> void:
	var ps := load(scene_path) as PackedScene
	if ps == null:
		print("[shot] 打不开 ", scene_path)
		get_tree().quit(1)
		return
	add_child(ps.instantiate())
	_left = wait_frames
	if select_hero:
		_pick_hero.call_deferred()
	if select_base:
		_pick_base.call_deferred()
	if shot_kind == "talent":
		_open_talent.call_deferred()
	if shot_kind == "edit":
		_open_edit.call_deferred()

# 选中基地 → 右下角生产按钮（三种兵 ✓）
func _pick_base() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var base_node = get_tree().get_first_node_in_group("building")
	if base_node == null:
		print("[shot] 没找到基地")
		return
	EventBus.selection_changed.emit([base_node])
	await get_tree().process_frame
	var bp = get_tree().root.find_child("BuildPanel", true, false)
	var grid = null if bp == null else bp.get_node_or_null("Panel/Box/SoldierGrid")
	if grid != null:
		var names: Array = []
		for c in grid.get_children():
			names.append(c.name)
		print("[shot] 生产按钮=", names)

# 打开 UI 编辑模式（方案 C）：看框、手柄、底部操作条对不对 ✓
func _open_edit() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	# 截图要看**默认布局** ✓（不然会被上一次跑留下的存档带着走 ✗）
	var ui0 = get_tree().get_first_node_in_group("ui_layout")
	if ui0 != null:
		ui0.clear_save()
	EventBus.ui_edit_mode_requested.emit(true)
	await get_tree().process_frame
	await get_tree().process_frame
	var ui = get_tree().get_first_node_in_group("ui_layout")
	if ui == null:
		print("[shot] 没找到 ui_layout 服务")
		return
	print("[shot] 编辑模式=", ui.editing, " 注册面板=", ui.ids())
	# 真机能不能写存档？（headless 自检里 user:// 报过 err=12 ✗ 要查清 ✓）
	# 【自动验证】拖右下角能缩放吗？（首版手柄用 Button ✗ 收不到移动事件 → 按了没反应 ✓ 这条就是防它复发 ✓）
	var probe_id: String = ""
	for pid in ui.ids():
		if ui.is_resizable(String(pid)):
			probe_id = String(pid)
			break
	if probe_id != "" and ui.overlay != null:
		var before: Rect2 = ui.rect_of(probe_id)
		var press := InputEventMouseButton.new()
		press.button_index = MOUSE_BUTTON_LEFT
		press.pressed = true
		ui.overlay._on_handle_input(press, probe_id)
		var mv := InputEventMouseMotion.new()
		mv.relative = Vector2(60, 40)
		ui.overlay._on_handle_input(mv, probe_id)
		var rel := InputEventMouseButton.new()
		rel.button_index = MOUSE_BUTTON_LEFT
		rel.pressed = false
		ui.overlay._on_handle_input(rel, probe_id)
		var after: Rect2 = ui.rect_of(probe_id)
		print("[shot] 缩放链路（", probe_id, "）：", before.size, " → ", after.size, "（应 +60/+40 且无吸附 ✓）")
		ui.reset()
	var err_save: int = ui.save_to("user://ui_layout.cfg")
	print("[shot] user:// 存档 err=", err_save, " 生效路径=", ui.active_path)
	var err_res: int = ui.save_to("res://tests/_shot_layout.cfg")
	print("[shot] res:// 存档 err=", err_res)
	var rr: int = ui.load_from("user://ui_layout.cfg")
	print("[shot] user:// 读回面板数=", rr)
	var tp = get_tree().root.find_child("TalentPanel", true, false)
	if tp != null:
		tp.visible = true
	await get_tree().process_frame

# 打开天赋页并悬停第一个天赋池格子（同时验证「窗口缩小 + 均分铺满 + 详情在右侧」✓）
func _open_talent() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var tp = get_tree().root.find_child("TalentPanel", true, false)
	if tp == null:
		print("[shot] 没找到 TalentPanel")
		return
	var ui1 = get_tree().get_first_node_in_group("ui_layout")
	if ui1 != null:
		ui1.clear_save()          # 天赋页也拍默认布局 ✓
	tp.visible = true
	tp.refresh_ui()
	await get_tree().process_frame
	await get_tree().process_frame
	var wp: Control = tp.get_node_or_null("WindowPanel")
	if wp != null:
		print("[shot] 天赋窗口 rect=", Rect2(wp.global_position, wp.size), " 锚点=", wp.anchor_left, "/", wp.anchor_right,
			" 视口=", get_viewport().get_visible_rect().size)
	var grid = tp.get_node_or_null("WindowPanel/TabContainer/PoolCenter/PoolGrid")
	if grid == null or grid.get_child_count() == 0:
		print("[shot] 天赋池格子为空")
		return
	var tab = tp.get_node_or_null("WindowPanel/TabContainer")
	if tab != null:
		tab.current_tab = 1                     # 切到「天赋池」页 ✓
	await get_tree().process_frame
	var cards: Array = GameManager.pool.all_cards
	var cell: Control = grid.get_child(mini(3, grid.get_child_count() - 1))
	if cards.size() > 3:
		tp._on_slot_hover(cards[3], cell)       # 悬停第 4 格 → 右侧显示详情 ✓
	await get_tree().process_frame
	await get_tree().process_frame
	print("[shot] 天赋页已打开：格子数=", grid.get_child_count(), " 列数=", grid.columns,
		" 单格=", (grid.get_child(0) as Control).custom_minimum_size,
		" ｜ 详情框 size=", tp.tip.size, " min=", tp.tip.custom_minimum_size, " 位置=", tp.tip.global_position)

# 等一帧再选（主场景的 SelectionController / HUD 要先 _ready ✓）
func _pick_hero() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var hero = get_tree().get_first_node_in_group("heroes")
	if hero == null:
		print("[shot] 没找到英雄，属性面板会是空的")
		return
	EventBus.selection_changed.emit([hero])
	print("[shot] 已选中英雄：", hero.name)

func _process(_d: float) -> void:
	_left -= 1
	if _left > 0:
		return
	var img := get_viewport().get_texture().get_image()
	if img == null:
		print("[shot] 拿不到视口图像")
		get_tree().quit(1)
		return
	var err := img.save_png(out_path)
	print("[shot] 保存 ", out_path, " err=", err, " 尺寸=", img.get_width(), "x", img.get_height())
	get_tree().quit(0)
