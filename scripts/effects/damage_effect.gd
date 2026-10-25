# scripts/effects/damage_effect.gd
# 伤害效果（第十四刀）：对**这次施法的目标集合**造成伤害。
#
# 【伤害从哪来】`amount`（基础值）× 技能等级倍率（复用技能既有的 `power_per_level`）——
#   不另造一套「技能伤害系数」：升级语义与属性类效果完全一致。
# 【走哪条公式】`use_defense = false`（默认）→ **无视防御**，直接 `take_damage(amount)`；
#   `true` → 走 `Combat.damage(amount, 目标防御)`（与普攻同一套攻防差）。
#   为什么默认无视防御：技能伤害被判防吃掉后数值不可预期（小怪防 20 就把 200 变 180），
#   测试与数值设计都会变糊；但保留开关，两种设计都能配。
# 【伤害落点】一律走目标的 `take_damage()`（五个单位都有）→ 自动接上血条广播 / 条件效果 / 死亡逻辑，
#   不另开一条伤害通道。
class_name DamageEffect
extends ActionEffect

@export var amount: float = 200.0          # 基础伤害（1 级）
@export var use_defense: bool = false      # false = 无视防御（默认）；true = 走 Combat.damage 减防御

func execute(ctx: Dictionary) -> Dictionary:
	var targets: Array = ctx.get("targets", [])
	var power: float = float(ctx.get("power", 1.0))
	# 技能伤害加成（第十五刀 A4）：读施法者的 SKILL_DAMAGE（池内存小数，0.20 = +20%）。
	# 【拿不到就算 0】施法者可能已经死了/被释放（投射物明确要求「施法者死后仍生效」）→ 伤害照打，只是没有加成 ✓
	var skill_bonus := 0.0
	var caster = ctx.get("caster")
	if caster != null and is_instance_valid(caster) and caster.get("stats") != null:
		skill_bonus = maxf(0.0, float(caster.stats.get_final(StatBlock.StatType.SKILL_DAMAGE)))
	var per_target: float = amount * power * (1.0 + skill_bonus)
	var hits := 0
	var total := 0.0
	var killed := 0
	var crits := 0        # 暴击次数（伤害结算层 ✓ 明细用于自检与飘字 ✓）
	for t in targets:
		if t == null or not is_instance_valid(t) or not t.has_method("take_damage"):
			continue
		# 【伤害结算层】技能伤害也走统一入口 ✓（`use_defense` 决定走「攻防差」还是「无视防御」✓）
		var res: Dictionary = DamagePipeline.strike(caster, t, per_target, float(t.get("defense")), true) if use_defense \
			else DamagePipeline.strike_raw(caster, t, per_target, true)
		var dmg: float = float(res["amount"])
		hits += 1
		total += dmg
		if bool(res.get("is_crit", false)):
			crits += 1
		if t.has_method("is_dead") and t.is_dead():
			killed += 1
	return {"ok": hits > 0, "hits": hits, "killed": killed, "damage": total, "per_target": per_target, "skill_bonus": skill_bonus, "crits": crits}
