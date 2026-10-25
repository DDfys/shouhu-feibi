# scripts/effects/sustained_aura_effect.gd
# **限时光环**（第十五刀 A1）：在落点放一个「范围 + 周期写属性 + 有时限」的区域 ——
# 圈内友军获得 `effects`（属性类），离开圈或到期就撤掉 ✓
#
# 与常驻光环的关系：**同一种效果、两种触发** —— 常驻 = 单位白板声明（永远开着）；限时 = 技能释放（有冷却/时限）✓
# 与 `SustainedAoeEffect` 的分工：那个的载荷是**行为类**（掉血圈）；这个的载荷是**属性类**（增益/减益圈）✓
class_name SustainedAuraEffect
extends ActionEffect

const DEFAULT_SCENE := "res://scenes/combat/sustained_aura.tscn"

@export var radius: float = 150.0
@export var duration: float = 4.0
@export var effects: Array[CardEffect] = []       # 圈内单位获得的属性类效果
@export var friend_only: bool = true              # 默认友方（限时光环）；false = 敌方减益领域
@export var scene: PackedScene                    # 留空 → 默认场景
@export var texture: Texture2D                    # **美术插口**：圈内底图（不挂就用占位圆 ✓）

func execute(ctx: Dictionary) -> Dictionary:
	if effects.is_empty():
		return {"ok": false, "reason": "no_effects"}
	var caster = ctx.get("caster")
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	var parent: Node = caster.get_parent()
	if parent == null:
		return {"ok": false, "reason": "no_parent"}
	if not PeriodicActionInstance.can_spawn(caster.get_tree()):
		push_warning("[SustainedAuraEffect] 持续行为已达上限 %d，本次不生成" % PeriodicActionInstance.MAX_ALIVE)
		return {"ok": false, "reason": "limit"}
	var ps: PackedScene = scene if scene != null else load(DEFAULT_SCENE)
	if ps == null:
		return {"ok": false, "reason": "no_scene"}
	var point: Vector2 = ctx.get("aim_point", (caster as Node2D).global_position)
	var inst = ps.instantiate()
	parent.add_child(inst)
	inst.setup_aura_zone(point, radius, duration, effects, friend_only, str(inst.get_instance_id()))
	inst.texture = texture                            # 表现层：只影响 _draw ✓
	return {"ok": true, "node": inst, "point": point, "radius": radius, "duration": duration,
		"friend_only": friend_only, "effects": effects.size()}
