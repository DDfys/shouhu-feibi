# scripts/effects/projectile_effect.gd
# 投射物效果（第十四刀批 2A）：**生成一个真实体飞出去**，不是「瞬间结算 + 动画」。
# 飞行中由 `ProjectileInstance` 逐帧推进 + 线段判定命中；命中时执行 `payload` 里的行为效果。
# 数量上限：`PeriodicActionInstance.can_spawn()`（组计数，超限拒绝生成并打一行日志）。
class_name ProjectileEffect
extends ActionEffect

const DEFAULT_SCENE := "res://scenes/combat/projectile.tscn"

@export var speed: float = 900.0
@export var max_range: float = 700.0
@export var hit_radius: float = 18.0
@export var payload: Array[ActionEffect] = []      # 命中时执行什么（通常是 DamageEffect）
@export var scene: PackedScene                     # 留空 → 默认场景（挂美术时改这里）
@export var texture: Texture2D                     # **美术插口**：投射物贴图（不挂就用占位小圆 ✓）

func execute(ctx: Dictionary) -> Dictionary:
	var caster = ctx.get("caster")
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	var parent: Node = caster.get_parent()
	if parent == null:
		return {"ok": false, "reason": "no_parent"}
	if not PeriodicActionInstance.can_spawn(caster.get_tree()):
		push_warning("[ProjectileEffect] 投射物已达上限 %d，本次不生成" % PeriodicActionInstance.MAX_ALIVE)
		return {"ok": false, "reason": "limit"}
	var ps: PackedScene = scene if scene != null else load(DEFAULT_SCENE)
	if ps == null:
		return {"ok": false, "reason": "no_scene"}
	var inst = ps.instantiate()
	parent.add_child(inst)                                   # 先进树（父节点不一定在原点）
	inst.setup_projectile(caster, ctx.get("aim_direction", Vector2.RIGHT), payload, ctx, speed, max_range, hit_radius)
	inst.texture = texture                                   # 表现层：只影响 _draw ✓
	inst.global_position = (caster as Node2D).global_position  # 再摆位置：从施法者身上出发
	return {"ok": true, "node": inst, "speed": speed, "max_range": max_range}
