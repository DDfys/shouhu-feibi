# scripts/effects/aura_data.gd
# 光环数据（第十三刀）：**一个光环 = 一个范围查询 + 一组效果**，写进 .tres 就能用。
#
# 【它是第三个写入方】（第一个是条件效果，第十二刀；第三个是技能，本刀第二批）：
#   · 条件效果：条件满足 → 写一次，永久；
#   · **光环**：每 0.25 秒把 effects 写进「范围内符合 filter 的单位」的容器，离开范围就删 key；
#   · 技能（批 2）：按键触发 → 写一次，duration 秒后删。
# 三者共用同一个容器（`active_effects`）与同一套写入方（EffectWriter），**容器与重算路径不为它们改一行**。
#
# 【本刀不做】限时光环（那本质就是技能：限时写入）、光环叠加规则（同名覆盖）、负值光环的专门设计（数值上已支持负数）。
class_name AuraData
extends Resource

# 光环挑哪一边的单位。**刻意不复用 UnitData.Faction**：那是「单位属于哪一边」（只有两档），
# 这里是「光环挑哪一边」（多一个 ANY），两个枚举混用会让 ANY 漏进单位数据。
enum FactionFilter { FRIENDLY, ENEMY, ANY }

@export var aura_name: String = ""            # 唯一名（同一个持有者上的同名光环 = 同一个光环）
@export var range: float = 250.0               # 影响半径（像素）
@export var faction_filter: FactionFilter = FactionFilter.FRIENDLY
@export var effects: Array[CardEffect] = []    # 写进目标容器的效果（通常 target_scope = TEAM、target_type = ALL_UNITS）
@export var icon: Texture2D                      # 技能栏 E 槽的图标（被动占格子；没图标就显示名字）

# 光环的稳定身份：用名字。空名兜底成 aura（一个持有者挂两个无名光环 = 互相覆盖）。
func uid() -> String:
	return aura_name if aura_name != "" else "aura"

# 这个光环要不要作用到这个单位上。
# 【阵营判定复用已有的 enemies 组】不新增字段：怪物一律进 enemies（enemy.gd:116），玩家单位都不进。
#   「友方 = 不在 enemies 组里」这一条只写在这里；将来真出现第三方阵营，改成显式 faction 字段即可（一处改）。
func accepts(target) -> bool:
	if target == null or not is_instance_valid(target):
		return false
	if not TargetQuery.is_unit(target):
		return false        # 不在 units_all（例如基地：它**不走属性层**，写了也不会生效）
	var is_enemy: bool = TargetQuery.is_enemy(target)
	match faction_filter:
		FactionFilter.ENEMY:
			return is_enemy
		FactionFilter.ANY:
			return true
		_:
			return not is_enemy
