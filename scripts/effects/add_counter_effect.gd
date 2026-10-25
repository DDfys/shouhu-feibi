# scripts/effects/add_counter_effect.gd
# 【批 34-Q】**计数器 +N** ✓ —— 行为类效果（用户写法：`荣光+1` / `每回合旧部计数+1` / `每回合+1刷新次数` ✓）
#
# 计数器存在**玩家**身上 ✓（`TalentSlot.counters` ✓ 每玩家独立 ✓ 联机不用同步 ✓）
# ⚠️ 已知：`刷新次数` 目前**没有消费者** ✗ —— 抽卡面板的刷新是**收费**的 ✓（`Economy.REFRESH_COST` ✓）
#   → 计数器能存 ✓ 但「用免费次数刷新」的 UI/逻辑**还没做** ✗（如实标注 ✗ 不是假装能用 ✗）
class_name AddCounterEffect
extends ActionEffect

@export var counter_name: String = "荣光"   # 计数器名 ✓（荣光 / 旧部 / 武道造诣 / 刷新次数 ✓）
@export var amount: int = 1                  # 每次加多少 ✓

func execute(ctx: Dictionary) -> Dictionary:
	if counter_name == "" or amount == 0:
		return {"ok": false, "reason": "empty"}
	# 【解耦 · 2026-10-25】按 ctx 解析归属玩家 ✓（原来直连 get_local_player() ✗）
	var p = ActionRunner.player_of(ctx)
	if p == null or p.talent_slot == null:
		return {"ok": false, "reason": "no_player"}
	p.talent_slot.add_counter(counter_name, amount)
	print("【计数器】", counter_name, " ", ("+" if amount > 0 else ""), amount, " → ", p.talent_slot.get_counter(counter_name))
	return {"ok": true, "counter": counter_name, "value": p.talent_slot.get_counter(counter_name)}
