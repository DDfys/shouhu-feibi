# scripts/effects/reset_cooldown_effect.gd
# 【批 6.24】**立即刷新技能冷却** ✓（用户表：`云龙九现：技能命中后，有20%概率立即刷新技能CD` ✓）
#
# 【为什么是 ActionEffect 不是 CardEffect】判据照旧 ✓：不参与属性计算 ✗、一次性触发 ✓，
#   由 `ActionRunner.run_all(actions, ctx)` 执行 ✓（ARCHITECTURE §十七：行为类不进容器 ✓）。
#   ⚠️ 挂在**条件效果的 `.actions`** 里 ✓（`ConditionalEffect.actions` ✓）—— 由触发时机驱动 ✓ 不是获得卡时 ✓
#
# 【作用对象】刷新**施法者自己**的技能书 ✓（不刷新队友 ✓ 用户没要求 ✓）
class_name ResetCooldownEffect
extends ActionEffect

@export var only_slot: int = -1   # -1 = 刷新全部槽位 ✓；>=0 只刷新那一个 ✓（预留 ✓）

func execute(ctx: Dictionary) -> Dictionary:
	var caster = ctx.get("caster", null)
	if caster == null or not is_instance_valid(caster):
		return {"ok": false, "reason": "no_caster"}
	if not caster.has_method("skill_book"):
		return {"ok": false, "reason": "no_skill_book"}
	var book = caster.skill_book()
	if book == null:
		return {"ok": false, "reason": "no_book"}
	if only_slot < 0:
		book.reset_cooldowns()
		return {"ok": true, "reset": "all"}
	book.reset_slot_cooldown(only_slot)
	return {"ok": true, "reset": only_slot}