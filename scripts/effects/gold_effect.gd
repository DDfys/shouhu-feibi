# scripts/effects/gold_effect.gd
# 加金币（批 13-B）—— 行为类效果的一员 ✓
#
# 【它证明了 ActionEffect 那个扩展点是对的】本文件是**新增**的 ✓：不改基类、不改 ActionRunner、
#   不改 SkillBook、不改 ConditionRunner 的分发 ✓ —— 只在两个数组里加一项就能用 ✓
#   （技能里 `actions` 能挂 ✓ 条件效果触发时也能挂 ✓）
class_name GoldEffect
extends ActionEffect

# 「全给」和「按比例」两种都要 ✓（用户明确：A/B 分叉不冲突就都做成字段 ✓）
enum GoldMode { FLAT, PERCENT }

@export var gold_mode: GoldMode = GoldMode.FLAT
@export var gold_amount: int = 10          # FLAT：直接加这么多
@export var gold_percent: float = 0.1      # PERCENT：按**当前金币**的百分比（0.1 = 加 10%）

func execute(ctx: Dictionary) -> Dictionary:
	# 【解耦 · 2026-10-25】按 ctx 解析归属玩家 ✓（原来硬连 GameManager.players[0] ✗ 多人结算错人 ✗）
	var p = ActionRunner.player_of(ctx)
	if p == null:
		return {"ok": false, "reason": "no_player", "gold": 0}
	var gain: int = gold_amount
	if gold_mode == GoldMode.PERCENT:
		gain = int(round(float(p.gold) * gold_percent))
	if gain <= 0:
		return {"ok": false, "reason": "zero", "gold": 0}
	GameManager.add_gold_for(p.peer_id, gain)
	return {"ok": true, "gold": gain, "mode": gold_mode}
