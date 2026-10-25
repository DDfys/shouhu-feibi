# scripts/effects/sustained_aoe_instance.gd
# 持续 AOE 实例（第十四刀批 2A）：**静止在落点**，每周期对范围内敌人执行效果，`duration` 到消失。
# 职责划分很清楚：`_query()` 只回答「这一周期谁在里面」，`_draw()` 只回答「长什么样」。
class_name SustainedAoeInstance
extends PeriodicActionInstance

@export var radius := 150.0           # 影响半径（用户拍板默认值）
@export var friend_only := false      # false = 打敌人（敌方领域）；true = 只作用友军（限时光环）
@export var aoe_color := Color(0.62, 0.34, 0.92, 0.22)
@export var rim_color := Color(0.82, 0.62, 1.0, 0.75)
# 友方领域换个色调（_draw 用；绿 = 增益，紫 = 伤害）
@export var friend_color := Color(0.34, 0.85, 0.45, 0.20)
@export var friend_rim := Color(0.62, 1.0, 0.70, 0.75)
# **美术插口**（批次 D）：圈内底图（不挂就用纯色圆 ✓ 表现层不影响判定 ✓）
@export var texture: Texture2D = null

func setup_aoe(caster_node, point: Vector2, r: float, interval: float, dur: float,
		effs: Array, ctx: Dictionary, friends_only: bool = false) -> void:
	radius = r
	friend_only = friends_only
	setup(caster_node, interval, dur, effs, ctx)
	global_position = point              # 落点 = 点击位置（进树后再设，父节点不一定在原点）

func _query() -> Array:
	# friend_only=true → 圈内友军（限时光环）；false → 圈内敌人（敌方领域）。阵营判定始终只走 TargetQuery 一处 ✓
	return TargetQuery.in_range(self, radius, friend_only, false)

func _draw() -> void:
	var body: Color = friend_color if friend_only else aoe_color
	var rim: Color = friend_rim if friend_only else rim_color
	if texture != null:
		draw_texture_rect(texture, Rect2(-Vector2(radius, radius), Vector2(radius * 2.0, radius * 2.0)), false)
	else:
		draw_circle(Vector2.ZERO, radius, body)
	draw_arc(Vector2.ZERO, radius, 0.0, TAU, 48, rim, 2.0)
	draw_circle(Vector2.ZERO, 6.0, rim)
