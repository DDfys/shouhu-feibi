# scripts/effects/sustained_direction_effect.gd
# 持续方向效果（第十四刀批 2A）：从施法者位置朝**瞄准方向**生成一条持续判定带（火焰喷射 / 光柱）。
class_name SustainedDirectionEffect
extends ActionEffect

const DEFAULT_SCENE := "res://scenes/combat/sustained_direction.tscn"

@export var length: float = 350.0
@export var width: float = 40.0
@export var tick_interval: float = 0.25
@export var duration: float = 3.0
@export var payload: Array[ActionEffect] = []
@export var scene: PackedScene

func execute(ctx: Dictionary) -> Dictionary:
	var caster = ctx.get("caster")
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	var parent: Node = caster.get_parent()
	if parent == null:
		return {"ok": false, "reason": "no_parent"}
	if not PeriodicActionInstance.can_spawn(caster.get_tree()):
		push_warning("[SustainedDirectionEffect] 持续行为已达上限 %d，本次不生成" % PeriodicActionInstance.MAX_ALIVE)
		return {"ok": false, "reason": "limit"}
	var ps: PackedScene = scene if scene != null else load(DEFAULT_SCENE)
	if ps == null:
		return {"ok": false, "reason": "no_scene"}
	var inst = ps.instantiate()
	parent.add_child(inst)
	inst.setup_direction(caster, (caster as Node2D).global_position, ctx.get("aim_direction", Vector2.RIGHT),
		length, width, tick_interval, duration, payload, ctx)
	return {"ok": true, "node": inst, "direction": ctx.get("aim_direction", Vector2.RIGHT)}
