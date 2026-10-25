# scripts/units/soldier_data.gd
# 兵的白板。
#
# 【为什么建 SoldierData，而基地不建 BaseData】判据与 TowerData 完全一致 ——「**有没有独有数据字段**」：
#   基地要的字段全在 UnitData 里，它的专属性是**行为**不是数据 → 不建 BaseData；
#   兵有两个 UnitData 里没有的字段：**生产费用**与**生产时间** → 建 SoldierData。
#   （还有一个行为参数 aggro_radius，见下。）
#
# 【价格与生产时间的唯一出处】和 TowerData.build_cost 同规矩：挂在自己的白板上，
#   不进 scripts/core/economy.gd（那是对局经济常量：开局金币 / 抽卡 / 刷新），
#   更不在 UI 里写字面量。
class_name SoldierData
extends UnitData

@export_group("生产")
# 生产一只兵的费用（金币）。
@export var build_cost: int = 75
# 生产一只兵需要几秒（队列里每只各算各的，不是整队共用）。
@export var build_time: float = 3.0

@export_group("定位")
# 【兵种多样性】三种基础兵靠**角色**区分（第十六刀批 2）——
#   MELEE   步兵：近战（射程小 ✓ 撞见就打 ✓）
#   ARCHER  弓箭手：远程物理（射程大 ✓ 行为与步兵同款 ✓ 差别只在数据 ✓）
#   HEALER  牧师：**治疗**（只对**受伤的友军**施法 ✓ 不打敌人 ✓ 治疗量 = 自己的 `attack` ✓）
# ⚠️ 三者**共用同一份 `soldier.gd`** ✗ 不各写一个脚本 —— 差异全在这份白板上 ✓（与塔/怪同规矩 ✓）
enum Role { MELEE, ARCHER, HEALER }
@export var role: Role = Role.MELEE

@export_group("行为")
# 「攻击移动 / 自动索敌」的撞见半径：走进这个范围才转攻，出了就继续走。
# 语义与 EnemyData.aggro_radius 同口径（都是「路上撞见谁」的距离），不是攻击射程：
#   · UnitData.attack_range（射程）= 能不能打到
#   · aggro_radius（撞见半径）= 会注意到谁、值不值得停下去打
# 两者混用会让兵「贴着敌人身子走过去才开打」——攻击移动看起来像没生效。
@export var aggro_radius: float = 220.0
