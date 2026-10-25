# tools/make_bumie_card.gd
# 【一次性】生成一张**免死**测试卡 ✓ 证明 near_death_heal 真的能用 ✓
#   用户规则：「濒死免死 = 英雄没死，免疫这次伤害后恢复血量」✓
extends SceneTree
func _init() -> void:
	var c := CardData.new()
	c.id = "test_bumie"
	c.card_name = "测试·濒死免死"
	c.effect_text = "濒死时免疫该次伤害并回复 40% 最大生命（内置 30 秒 CD）。仅用于验证免死机制。"
	c.rarity = CardData.Rarity.UR
	# ⚠️ 条件效果走 `conditional_effects` ✓（ConditionalEffect 不是 CardEffect ✗ 不能塞 effects ✓）
	var ce := ConditionalEffect.new()
	ce.trigger = EffectCondition.TriggerType.NEAR_DEATH
	ce.trigger_param = 0.0
	ce.mode = ConditionalEffect.Mode.ONCE
	ce.near_death_heal = 0.4
	ce.cooldown = 30.0
	ce.description = "濒死免死（回 40% 最大生命）"
	var conds: Array[ConditionalEffect] = [ce]
	c.conditional_effects = conds
	var err := ResourceSaver.save(c, "res://data/cards/test_bumie.tres")
	print("免死卡保存 err=", err, "（0 = OK ✓）")
	quit()