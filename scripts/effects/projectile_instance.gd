# scripts/effects/projectile_instance.gd
# 投射物实例（第十四刀批 2A）：逐帧直线飞行、**无限穿透**、同一敌人只打一次、到射程尽头消失。
#
# 【命中判定用「线段-圆」而不是「当前点距离」】一帧能飞 15 像素（900 px/s ÷ 60），
#   只判当前位置会**漏掉中间经过的敌人**（越快的投射物漏得越多）。所以每帧拿「上一帧位置 → 这一帧位置」
#   这条线段去查 `TargetQuery.in_capsule()`。
# 【施法者死后仍生效】实例挂在**施法者的父节点**下，不跟着施法者走；payload 里也用不上施法者。
class_name ProjectileInstance
extends PeriodicActionInstance

@export var speed := 900.0            # px/s（60fps 下每帧 15px < 单位半径，不会跨帧穿模）
@export var max_range := 700.0        # 射程上限（走到就消失）
@export var hit_radius := 18.0        # 命中半径（再叠一个单位半径，见 _hit_along）
@export var body_radius := 6.0        # _draw 小圆半径（表现层，最简视觉）
# **美术插口**（第十五刀批次 D）：挂上贴图就用贴图，不挂就用上面的小圆占位 ✓ —— 表现层不影响任何判定 ✓
@export var texture: Texture2D = null

var direction := Vector2.RIGHT
var _travelled := 0.0
var _hit: Dictionary = {}             # instance_id → true：**同一敌人只打一次**

func setup_projectile(caster_node, dir: Vector2, effs: Array, ctx: Dictionary,
		sp: float = 900.0, rng: float = 700.0, hr: float = 18.0) -> void:
	speed = sp
	max_range = rng
	hit_radius = hr
	direction = dir.normalized() if dir.length() > 0.001 else Vector2.RIGHT
	setup(caster_node, 1.0, 0.0, effs, ctx)      # tick 用不上（自己每帧动），duration 0 = 由射程收尾

func _physics_process(delta: float) -> void:
	var from := global_position
	var step := direction * speed * delta
	var to := from + step
	global_position = to
	_travelled += step.length()
	_hit_along(from, to)
	queue_redraw()
	if _travelled >= max_range:
		_expire()

# 这一帧扫过的线段上，所有**还没被这个投射物打过**的敌人各吃一次 payload
func _hit_along(from: Vector2, to: Vector2) -> void:
	var cands := TargetQuery.in_capsule(from, to, hit_radius + body_radius * 2.0, false)
	for t in cands:
		if not is_instance_valid(t):
			continue
		var id: int = t.get_instance_id()
		if _hit.has(id):
			continue
		_hit[id] = true
		ActionRunner.run_all(effects, tick_ctx([t]))

func hit_count() -> int:
	return _hit.size()

func travelled() -> float:
	return _travelled

func _query() -> Array:
	return []          # 投射物不用周期查询（自己每帧线段判定）

func _draw() -> void:
	if texture != null:
		var s := texture.get_size()
		draw_texture(texture, -s * 0.5)          # 以贴图中心对齐实例原点 ✓
		return
	draw_circle(Vector2.ZERO, body_radius, Color(1.0, 0.92, 0.45, 0.95))
	draw_circle(Vector2.ZERO, body_radius * 1.8, Color(1.0, 0.85, 0.3, 0.25))
