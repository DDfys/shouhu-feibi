# scripts/skills/skill_data.gd
# 主动技能数据（第十三刀 · 批 2）：**一个技能 = 一次范围查询 + 一组限时效果**，写进 .tres 就能用。
#
# 【它是第四个写入方】（前三个：条件效果、光环、词缀/被动），与光环共用同一套东西：
#   · 容器：目标节点的 `active_effects`；
#   · 写入方：`EffectWriter.write/remove`；
#   · 范围查询：`TargetQuery`。
# 与光环的区别只有「**什么时候写**」：光环是每 0.25 秒周期写，技能是**按键事件写一次、duration 秒后删**。
#
# 【本刀只做 duration > 0 的持续效果】duration = 0 的瞬发伤害需要 DamageEffect 子类，属于另一套机制，本刀不做。
# 【本刀不做】施法动作 / 前摇后摇 / 动画特效 / 点地面选目标（技能一律**以自己为中心、立即生效**）/ 自动施放。
class_name SkillData
extends Resource

# 主动技能的槽位数（第十四刀批 2A：固定枚举 → 动态索引）。
# 【为什么改成索引】多出必杀技 / 变身技能集后，「Q/W/R 三槽」不够用；索引还能让技能栏按数据自动出格子，
#   不必为每个新槽位改一次 UI 与键位代码。
# 【被动光环不占技能槽】它是**独立的一格**（技能栏右侧、不响应按键、不可点），数据仍是 UnitData.auras。
const SLOT_COUNT := 12

# 槽位索引 0..11。越界（手改 .tres 写歪）不崩：`normalized_slot()` 会夹回范围内，SkillBook 载入时打警告。
@export_range(0, 11) var slot_index: int = 0

# 技能作用到谁。SELF 忽略 range；FRIENDLY / ENEMY 走 TargetQuery + range。
enum TargetFilter { SELF, FRIENDLY, ENEMY }

# **怎么选目标**（第十四刀批 2A）。以前只有「按键立即生效」一种，现在分四类：
#   SELF      —— 按键立即生效（以施法者自己为中心，旧行为）
#   UNIT      —— 按键进待命 → **点单位** → 释放（单体指向；合法性与射程按 target_filter / range 判）
#   POINT     —— 按键进待命 → **点地面** → 释放（落点 = 点击位置，供持续 AOE 这类用）
#   DIRECTION —— 按键进待命 → **点地面** → 释放（方向 = 施法者→点击点，供投射物 / 喷射用）
# 【为什么要分】属性类效果不需要点地面；**行为类效果按目标类型**才需要（用户定稿的口径）。
enum TargetMode { SELF, UNIT, POINT, DIRECTION }

@export var skill_name: String = ""                          # 唯一名（容器 key 用它
# 【中文名】（批 10）只用于**显示** ✓（编辑器列表 / 悬浮详情 ✓）—— 空的就退回 `skill_name` ✓；
#   ⚠️ 千万别拿它当 key 用 ✗：容器 key 与去重都只认 `skill_name` ✓
@export var display_name: String = ""
# 【伤害修正器】（批 10）技能**持续期内**给自己挂的伤害修正 ✓ —— 例：
#   「增加攻击力的同时受到的伤害也增加」= `VICTIM + MULTIPLY(value=0.2)` ✓（受击方视角 ×1.2 ✓）
@export var damage_modifiers: Array[DamageModifier] = []
@export var cooldown: float = 8.0                             # 1 级冷却（秒）
@export var cost: int = 1                                     # 升一级花几点技能点
@export var target_filter: TargetFilter = TargetFilter.SELF
@export var target_mode: TargetMode = TargetMode.SELF      # 默认 SELF：老数据不用改就是原来的行为
@export var range: float = 250.0                              # 影响半径（SELF 忽略）
@export var effects: Array[CardEffect] = []
# **行为类**效果（第十四刀）：一次性触发（伤害 / 召唤 / 将来的投射物 / 变身），**不进 active_effects 容器**。
# 与 `effects` 的关系：一次释放先写属性（持续）再执行行为（一次性）；两者共用同一批目标。
# 类型是 `Array[ActionEffect]`（与 `Array[CardEffect]` **不同类型** → 放错位置在编辑器里就报错，见 action_effect.gd）。
@export var actions: Array[ActionEffect] = []
@export var duration: float = 5.0                             # 持续秒数（**必须 > 0**，见文件头）
@export var icon: Texture2D
@export var max_level: int = 4
@export var power_per_level: float = 0.5   # 每级数值倍率 +50%（相对 1 级）—— 升级只改数值与冷却
@export var cd_per_level: float = 0.1      # 每级冷却 -10%（相对 1 级）

func id() -> String:
	return skill_name if skill_name != "" else "skill"

# 实际生效的槽位（0..SLOT_COUNT-1）。所有按槽位找技能的地方都用它，不要在别处再夹一次。
func normalized_slot() -> int:
	return clampi(slot_index, 0, SLOT_COUNT - 1)

# 等级 → 数值倍率（1 级 = 1.0）
func level_power(level: int) -> float:
	return 1.0 + power_per_level * float(maxi(0, level - 1))

# 等级 → 冷却秒数（有下限，避免配出 0 冷却把技能变成刷屏）
func level_cooldown(level: int) -> float:
	return maxf(0.5, cooldown * maxf(0.0, 1.0 - cd_per_level * float(maxi(0, level - 1))))

# 按等级缩放后的效果**副本**（不改 .tres 里那份共享对象 —— 那是所有单位共用的）
# 只缩放 StatModifierEffect 的数值；成长类效果（GrowthEffect）不缩放（技能不该带成长）。
func scaled_effects(level: int) -> Array:
	var k := level_power(level)
	var out: Array = []
	for e in effects:
		if e == null:
			continue
		var c: CardEffect = e.duplicate()
		if c is StatModifierEffect:
			(c as StatModifierEffect).value = (c as StatModifierEffect).value * k
		out.append(c)
	return out

func filter_name() -> String:
	match target_filter:
		TargetFilter.FRIENDLY:
			return "友军"
		TargetFilter.ENEMY:
			return "敌人"
		_:
			return "自己"
