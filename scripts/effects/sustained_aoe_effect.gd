# scripts/effects/sustained_aoe_effect.gd
# 持续 AOE 效果（第十四刀批 2A）：在**落点**生成一个静止的持续领域，每周期对范围内敌人执行 `payload`。
class_name SustainedAoeEffect
extends ActionEffect

const DEFAULT_SCENE := "res://scenes/combat/sustained_aoe.tscn"

@export var radius: float = 150.0
# **只对友军生效**（第十五刀 A1）：false = 敌方领域（掉血圈，现有行为）；true = **限时光环**（圈内友军获益）。
# 有了它，「持续 AOE / 限时光环 / 治疗领域」共用同一个执行器，不需要第二套光环机制。
@export var friend_only: bool = false
@export var tick_interval: float = 0.5
@export var texture: Texture2D                     # **美术插口**：圈内底图（不挂就用占位圆 ✓）
@export var duration: float = 4.0
@export var payload: Array[ActionEffect] = []      # 每周期执行什么（通常是 DamageEffect）
@export var scene: PackedScene

func execute(ctx: Dictionary) -> Dictionary:
	var caster = ctx.get("caster")
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	var parent: Node = caster.get_parent()
	if parent == null:
		return {"ok": false, "reason": "no_parent"}
	if not PeriodicActionInstance.can_spawn(caster.get_tree()):
		push_warning("[SustainedAoeEffect] 持续行为已达上限 %d，本次不生成" % PeriodicActionInstance.MAX_ALIVE)
		return {"ok": false, "reason": "limit"}
	var ps: PackedScene = scene if scene != null else load(DEFAULT_SCENE)
	if ps == null:
		return {"ok": false, "reason": "no_scene"}
	var point: Vector2 = ctx.get("aim_point", (caster as Node2D).global_position)
	var inst = ps.instantiate()
	parent.add_child(inst)
	inst.setup_aoe(caster, point, radius, tick_interval, duration, payload, ctx, friend_only)
	inst.texture = texture                           # 表现层：只影响 _draw ✓
	return {"ok": true, "node": inst, "point": point, "radius": radius, "duration": duration, "friend_only": friend_only}
