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
