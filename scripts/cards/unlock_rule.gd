# scripts/cards/unlock_rule.gd
# 【批次 34-F】**解锁规则** ✓ —— 替代原来的「系列张数」模型 ✗
#
# 用户模型（2026-10-23 对齐 ✓）：
#   · 开局天赋池只有**入口卡**（老乞丐的旧书摊 ✓ 词条含「入口卡」✓）
#   · 抽到入口卡后，**后续卡按各自的解锁条件**逐张进池 ✓（不是一次性全进 ✗）
#   · 之后每次「获得卡 / 击杀 / 波次结算 / 计数器变化」都**重新评估全表** ✓
#
# 为什么用「事件 → 全表重评估」而不是「入口卡主动加一批」：
#   条件是混杂的（前置卡 ✓ 任一 ✓ 集齐 ✓ 计数阈值 ✓ 概率 ✓ 效果直接给 ✓）
#   统一评估才能全部覆盖 ✓ 且**新增卡只加数据不改代码** ✓
#
# 联机 ✓：解锁状态**每玩家独立**（用户拍板 ✓）→ 不需要同步 ✓
#   概率类一律走 `Rng` ✓（联机时 Host 掷骰 ✓）
class_name UnlockRule
extends Resource

enum Kind {
	UNDECIDED,          # 0 未定（不进池 ✗）
	START,              # 1 入口卡（开局就在池里 ✓）
	AFTER_CARD,         # 2 获得 card_ids 里**任意一张**后进池 ✓（含「任一 ✓」语义）
	OWNED_IF_ACQUIRE,   # 3 获得 card_ids[0] 时，若**已拥有** card_ids[1] → 进池 ✓
	COLLECT_SET,        # 4 **集齐** card_ids 全部 → 进池 ✓
	COUNTER_THRESHOLD,  # 5 counter_name 计数 ≥ threshold → 进池 ✓
	RNG_ONCE,           # 6 获得 card_ids 里任意一张后，chance 概率进池（**只判一次** ✓）
	UPGRADE_ON_EVENT,   # 7 card_ids[0] **满层**后，每次事件 chance 概率**替换（保留）**为本卡 ✓
	GRANTED_BY_EFFECT,  # 8 **只能由效果给**（池里永不出现 ✗ 例：家族旧部 ✓ 随机武学 ✓）
	DIRECT_GRANT,       # 9 获得 card_ids[0] 时**直接获得**本卡，并**替换**掉 card_ids[0] ✓
	WIN_STREAK,         # 10 获得 card_ids[0] 后，**连胜** threshold 回合 → 进池 ✓
}

@export var kind: Kind = Kind.UNDECIDED
# 原表「解锁条件」列的原话 ✓ —— **显示用** ✓ 永远保留 ✓（改代码也不丢文案 ✓）
@export var text: String = ""
# 前置卡 / 一套卡 / 替换目标（含义由 kind 决定 ✓）
@export var card_ids: Array[String] = []
# 计数器名："旧部" / "荣光" / "武道造诣" … ✓
@export var counter_name: String = ""
# 【批 34-F】按**词条分类**判定的规则用（例：「获得任意一本**武学秘籍**后 20%」✓）
#   匹配方式是卡片词条列 split('，') 后包含该标签 ✓（词条列是分类来源 ✓ 用户表已填 ✓）
@export var category_tag: String = ""
@export var threshold: int = 0
# 概率（0.2 = 20% ✓）
@export var chance: float = 0.0

# 【批 34-F · 用户拍板】这条规则的效果**去哪** ✓ —— 每条规则的去向是**固定的** ✓ 不靠调用方判断 ✓
#   true  = **加入天赋池** → 等玩家**抽取** ✓（例：「获得初出茅庐后加入天赋池」✓）
#   false = **直接进已拥有** ✗ 不经过池子 ✓（例：「通过家族信物效果获得」✓「获得重建家族后直接获得」✓「满层后替换」✓）
func goes_to_pool() -> bool:
	match kind:
		Kind.START, Kind.AFTER_CARD, Kind.OWNED_IF_ACQUIRE, Kind.COLLECT_SET, \
		Kind.COUNTER_THRESHOLD, Kind.RNG_ONCE, Kind.WIN_STREAK:
			return true   # 进池 ✓ 等抽 ✓
		Kind.GRANTED_BY_EFFECT, Kind.DIRECT_GRANT, Kind.UPGRADE_ON_EVENT:
			return false  # 直接进已拥有 ✓（不经过池子 ✗）
	return false      # UNDECIDED：哪都不去 ✓

# 直接进已拥有一类（效果给的 / 直接给 / 替换）✓ —— 语义别名，代码可读性用
func grants_directly() -> bool:
	return kind == Kind.GRANTED_BY_EFFECT or kind == Kind.DIRECT_GRANT or kind == Kind.UPGRADE_ON_EVENT

# 需要**替换**掉一张已有卡（旧卡不再保留效果 ✓ 走进化语义 ✓）
func replaces_card() -> bool:
	return kind == Kind.DIRECT_GRANT or kind == Kind.UPGRADE_ON_EVENT

# 显示用一行说明（编辑器/日志 ✓）
func describe() -> String:
	if text != "":
		return text
	match kind:
		Kind.START: return "入口卡（开局解锁）"
		Kind.AFTER_CARD: return "获得 %s 后解锁" % str(card_ids)
		Kind.OWNED_IF_ACQUIRE: return "获得 %s 且拥有 %s 时解锁" % [str(card_ids), str(card_ids)]
		Kind.COLLECT_SET: return "集齐 %s 后解锁" % str(card_ids)
		Kind.COUNTER_THRESHOLD: return "%s ≥ %d 时解锁" % [counter_name, threshold]
		Kind.RNG_ONCE: return "获得 %s 后 %d%% 概率解锁（仅判一次）" % [str(card_ids), int(chance * 100.0)]
		Kind.UPGRADE_ON_EVENT: return "%s 满层后每次事件 %d%% 概率替换" % [str(card_ids), int(chance * 100.0)]
		Kind.GRANTED_BY_EFFECT: return "只能由效果获得"
		Kind.DIRECT_GRANT: return "获得 %s 时直接获得并替换" % str(card_ids)
		Kind.WIN_STREAK: return "连胜 %d 回合后解锁" % threshold
	return "未定（不进池）"
