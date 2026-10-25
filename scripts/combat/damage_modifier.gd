# scripts/combat/damage_modifier.gd
# 【伤害修正器 —— ARCHITECTURE 第十三章的「独立机制」】
#
# 为什么单独一个类：规格明确「**禁止把「对 Boss 伤害」这类条件修正塞进 `StatType`**」✗ ——
#   它不改属性值 ✓ 只改**伤害结算那一步**的结果 ✓（`Combat.damage()` 里也**不准写 if** ✗）。
#   「对 Boss 伤害 +10%」= 一条 `MULTIPLY 0.1 / 条件 VICTIM_IS_BOSS` ✓ 不需要任何新 StatType ✓
#
# 与属性层**正交**：同一个单位可以既有属性加成（StatBlock ✓）又有伤害修正器（本类 ✓）。
class_name DamageModifier
extends Resource

enum Kind {
	MULTIPLY,      # 伤害 ×(1 + value)：最常用的「对 X 伤害 +10%」✓
	ADD,           # 伤害 +value（固定值，吃不到倍率 ✓ 最后加 ✓）
	PENETRATION,   # 穿透：目标防御 ×(1 - value)（先削防御再走攻防差 ✓）
	CRIT_CHANCE,   # 暴击率（点数：0.25 = 25% ✓ 多条相加 ✓）
	CRIT_DAMAGE,   # 暴击伤害加值（0.5 = 暴击时 ×1.5 ✓ 多条相加 ✓）
	REFLECT,       # 反伤：受击后按 value 比例反弹给攻击者 ✓（在受击方身上 ✓）
}

enum Scope {
	ATTACKER,      # 挂在**出手方**身上（对 Boss 伤害 +10% ✓ 暴击 ✓ 穿透 ✓）
	VICTIM,        # 挂在**受击方**身上（受到 Boss 伤害 -10% ✓ 反伤 ✓）
}

enum Cond {
	NONE,
	VICTIM_IS_BOSS,        # 被打的是 Boss（`EnemyData.tier == BOSS` ✓ 规格：Boss 是 `type = SOLDIER` 的怪 ✓ 靠 tier 区分 ✓）
	VICTIM_IS_ENEMY,       # 打的是敌方阵营
	VICTIM_IS_BUILDING,    # 打的是建筑（塔 / 基地 ✓）
	SKILL_ONLY,            # 只有技能伤害算（普攻不算 ✓）
	BASIC_ONLY,            # 只有普攻算（技能不算 ✓）
	SELF_HP_BELOW,         # **出手方**血量比低于 cond_param 才算（残血狂暴 ✓）
	# 【批 6.21】**受击方**残血 ✓（用户表：`对血量低于25%的敌人，伤害提升50%` ✓）
	#   ⚠️ 与 `SELF_HP_BELOW` 方向相反 ✗ —— 那个看自己 ✓ 这个看目标 ✓
	VICTIM_HP_BELOW,
}

@export var kind: Kind = Kind.MULTIPLY
@export var value: float = 0.1
@export var scope: Scope = Scope.ATTACKER
@export var cond: Cond = Cond.NONE
@export var cond_param: float = 0.5
@export var id: String = ""            # 唯一名（容器 key / 台账用 ✓ 与卡 id 同款）

func describe() -> String:
	return "%s %s %.2f" % [Kind.keys()[kind], Cond.keys()[cond], value]
