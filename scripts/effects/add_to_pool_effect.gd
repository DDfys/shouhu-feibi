# scripts/effects/add_to_pool_effect.gd
# 【批 34-H】**加入天赋池** ✓ —— 行为类效果的一员（用户写法：「获取后将问道长生加入卡池」✓）
#
# ⚠️ 与 `GrantCardEffect` 的**根本区别**（用户 2026-10-23 拍板 ✓）：
#   · `GrantCardEffect` = **直接获得** ✓ 卡片立刻进「已拥有」✗ 不进池 ✗
#   · 本类 = **加入天赋池** ✓ 进池等玩家**抽取** ✓（不占格、不算拥有 ✓）
#
# 联机 ✓：池子是**每玩家独立** ✓（用户拍板 ✓）→ 只改本地玩家的池 ✓ 不用同步 ✓
class_name AddToPoolEffect
extends ActionEffect

@export var card_ids: Array[String] = []    # 要加入池的卡 id ✓（空则什么都不做 ✓）
@export var random_one: bool = false       # 多个 id 时：只随机加**一个** ✓（false = 全部加 ✓）

func execute(ctx: Dictionary) -> Dictionary:
	if card_ids.is_empty():
		return {"ok": false, "reason": "no_card_ids"}
	# 【解耦 · 2026-10-25】按 ctx 解析归属玩家 ✓（原来直连 get_local_player() ✗）
	var p = ActionRunner.player_of(ctx)
	if p == null or p.pool == null:
		return {"ok": false, "reason": "no_player"}
	var ids: Array = card_ids.duplicate()
	if random_one and ids.size() > 1:
		var only = Rng.pick(ids)
		ids = [only]
	var added: Array = []
	for cid in ids:
		var card: CardData = null
		for c in p.pool.all_cards:
			if String(c.id) == String(cid):
				card = c
				break
		if card == null:
			continue
		if card in p.pool.unlocked_cards:
			continue
		p.pool.unlocked_cards.append(card)
		added.append(card.card_name)
		print("【加入天赋池】", card.card_name)
	if added.is_empty():
		return {"ok": false, "reason": "no_match_or_already", "added": 0}
	return {"ok": true, "added": added.size(), "cards": added}
