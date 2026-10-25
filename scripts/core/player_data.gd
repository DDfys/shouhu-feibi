# scripts/core/player_data.gd
# 单个玩家的对局数据。所有跟玩家相关的东西都挂在这里，不要再往 GameManager 上加扁平字段。
class_name PlayerData
extends RefCounted

# 玩家选的流派（架构预留）
enum Playstyle { RPG, RTS }

var peer_id: int = 0                      # 单机时是 0
var gold: int = 0
var pool: CardPool                        # 待抽卡池
var talent_slot: TalentSlot               # 天赋格（属于玩家，不属于英雄）
var hero_progress: HeroProgress           # 英雄进度（灵魂）
# 【批 1 · 2026-10-24 新战斗流程】玩家生命值 ✓ 初始 100 ✓ 无上限 ✓ 不自然回复 ✓ 归零 = 游戏失败 ✓
const PLAYER_HP_INITIAL := 100
var player_hp: int = PLAYER_HP_INITIAL
# 【批 3 · 2026-10-24】备战阶段**准备就绪** ✓（全体都点了 → 立刻开下一波 ✓ 用户规则 ✓）
var ready_for_next_wave: bool = false

# ---- 以下为**旧基地血条**字段 ✗ 批 1 起**不参与任何判定** ✓ 仅保留作数据兜底 ✓ 批 5 删除 ----
#   [deprecated] 基地改成**无敌出兵点**后不再有血条/胜负 ✓
var base_hp: float = 0.0
var base_max_hp: float = 0.0
var base_alive: bool = true
var is_spectating: bool = false           # 观战状态
var playstyle: Playstyle = Playstyle.RPG
#   [deprecated] 游侠模式不需要了 ✓（用户 2026-10-24 ✓）批 5 删
var is_in_ranger_mode: bool = false

# 能不能建造 ✓（批 1 起恒为 true ✓ —— 基地不再可毁 ✓）
func can_build() -> bool:
	return true

# 该玩家是否已被击败 ✓（= 游戏失败判定依据 ✓）
func is_defeated() -> bool:
	return player_hp <= 0

# ---------- 【解耦 · 2026-10-25 蓝图B 第二刀】抽卡 / 刷新交易（每玩家一份 ✓ 联机天然正确 ✓）----------
# 交易规则（可抽判定 / 免费次数 / 扣钱）的**唯一出处**搬到这里 ✓ GameManager 只做本地玩家转发 + 广播 ✓

# 「能不能抽」必须看**可抽取**（已解锁 − 曾拥有 ✓）✗ 直接看 unlocked_cards 会误判 ✗
func try_draw(cost: int, luck: float) -> Array[CardData]:
	if pool == null or talent_slot == null or not pool.has_available(talent_slot):
		return []
	if not spend(cost):
		return []
	return pool.draw_five(talent_slot, luck)

# 【批 34-S】**刷新**（用户表：`每回合+1刷新次数` ✓）—— ㉠ 免费次数优先 ✓ ㉡ 没免费次数 → 扣金币 ✓
func try_refresh(cost: int, luck: float) -> Array[CardData]:
	if pool == null or talent_slot == null:
		return []
	if not pool.has_available(talent_slot):
		return []
	if talent_slot.get_counter("刷新次数") > 0:
		talent_slot.add_counter("刷新次数", -1)
		print("【免费刷新】剩余 ", talent_slot.get_counter("刷新次数"), " 次")
		return pool.draw_five(talent_slot, luck)
	if not spend(cost):
		return []
	return pool.draw_five(talent_slot, luck)

func free_refresh_count() -> int:
	return 0 if talent_slot == null else talent_slot.get_counter("刷新次数")

func can_afford_draw() -> bool:
	return gold >= Economy.DRAW_COST

func can_afford_refresh() -> bool:
	return free_refresh_count() > 0 or gold >= Economy.REFRESH_COST

# 扣本玩家的钱 ✓（**不发信号** ✗ —— 本地玩家余额广播归 GameManager ✓ 每玩家独立后信号语义才正确 ✓）
func spend(amount: int) -> bool:
	if gold >= amount:
		gold -= amount
		return true
	return false
