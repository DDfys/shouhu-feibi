# scripts/controls/selection_ring.gd
# 单位脚下的选中圈。**只负责画**：选中状态在 SelectionController，本脚本不判断谁被选中。
class_name SelectionRing
extends Node2D

@export var radius: float = 22.0
@export var ring_color: Color = Color(0.35, 1.0, 0.45)
@export var ring_width: float = 2.0

func _draw() -> void:
	draw_arc(Vector2.ZERO, radius, 0.0, TAU, 48, ring_color, ring_width, true)
