# scripts/effects/aura_ring.gd
# 光环范围圈（第十三刀）：画在**持有光环的单位**脚下，只有被选中时显示。
#
# 【为什么单独一个节点】与 SelectionRing 同款：脚下一个 Node2D 自己 _draw，
#   **只负责画** —— 谁持有光环在 AuraEmitter、选中状态在 SelectionController，本节点都不判断。
# 【为什么不每帧刷】可见性由持有者在 set_selected() 里切 visible（零每帧开销）；
#   半径变化（光环数据变了）由持有者调 set_ranges() 时 queue_redraw()。
class_name AuraRing
extends Node2D

@export var ring_color: Color = Color(0.45, 0.8, 1.0, 0.5)
@export var ring_width: float = 2.0

var ranges: Array[float] = []

func set_ranges(list: Array) -> void:
	ranges = []
	for v in list:
		ranges.append(float(v))
	queue_redraw()

func _draw() -> void:
	for r in ranges:
		draw_arc(Vector2.ZERO, r, 0.0, TAU, 64, ring_color, ring_width, true)
