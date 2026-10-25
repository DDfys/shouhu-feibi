# scripts/effects/sustained_direction_instance.gd
# 持续方向实例（第十四刀批 2A）：朝一个方向持续判定（火焰喷射 / 光柱），`duration` 到消失。
#
# 【位置是「施放时的施法者位置」】不是跟着施法者走 —— 本批不做跟随（跟随要每帧改方向，属于追踪类，已在「不做」清单里）。
# 【判定是线段带（胶囊）】与投射物同一套 `TargetQuery.in_capsule`：点到线段的最短距离 ≤ 半宽 + 单位半径。
class_name SustainedDirectionInstance
extends PeriodicActionInstance

@export var length := 350.0           # 判定长度（用户拍板默认值）
@export var width := 40.0             # 判定带宽（半宽 = width/2）
@export var flame_color := Color(1.0, 0.52, 0.18, 0.45)
@export var core_color := Color(1.0, 0.78, 0.32, 0.85)

var direction := Vector2.RIGHT

func setup_direction(caster_node, from_point: Vector2, dir: Vector2, len_px: float, w_px: float,
		interval: float, dur: float, effs: Array, ctx: Dictionary) -> void:
	length = len_px
	width = w_px
	direction = dir.normalized() if dir.length() > 0.001 else Vector2.RIGHT
	setup(caster_node, interval, dur, effs, ctx)
	global_position = from_point

func _query() -> Array:
	var to: Vector2 = global_position + direction * length
	return TargetQuery.in_capsule(global_position, to, width * 0.5 + 18.0, false)

func _draw() -> void:
	var to: Vector2 = direction * length
	draw_line(Vector2.ZERO, to, flame_color, width)
	draw_line(Vector2.ZERO, to, core_color, maxf(2.0, width * 0.25))
	draw_circle(Vector2.ZERO, width * 0.5, core_color)
