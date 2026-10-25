# scripts/controls/selection_box.gd
# 拖拽中的选框。**只负责画**世界坐标下的矩形，不含任何选择逻辑。
class_name SelectionBox
extends Node2D

const FILL_COLOR := Color(0.4, 0.95, 0.5, 0.12)
const BORDER_COLOR := Color(0.4, 0.95, 0.5, 0.85)

var _rect := Rect2()

func _ready() -> void:
	visible = false
	z_index = 100   # 画在单位上面

func show_rect(r: Rect2) -> void:
	_rect = r
	visible = true
	queue_redraw()

func hide_rect() -> void:
	visible = false

func _draw() -> void:
	draw_rect(_rect, FILL_COLOR, true)
	draw_rect(_rect, BORDER_COLOR, false, 1.0)
