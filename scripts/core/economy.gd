# scripts/core/economy.gd
# 对局经济数值的**唯一出处**。DESIGN「四.1 经济」里的数值都往这里放，
# 不要在 UI 或逻辑里再写字面量（抽卡费曾经硬编码在 draw_panel 里 3 处）。
#
# 只放常量，不放逻辑：扣钱走 GameManager.spend_gold()，
# 「扣钱 + 出 5 张」走 GameManager.try_draw()。
class_name Economy
extends RefCounted

const STARTING_GOLD := 2000   # 开局金币：够抽 2 次（抽卡 1000/次）
const DRAW_COST := 1000       # 抽卡一次的费用
const REFRESH_COST := 500     # 重掷一次候选的费用（只允许在 CHOOSING 状态用，见 draw_panel）
