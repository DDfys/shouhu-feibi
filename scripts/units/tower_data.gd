# scripts/units/tower_data.gd
# 塔的白板。
#
# 【为什么建 TowerData，而基地不建 BaseData】判据是「**有没有独有数据字段**」（ARCHITECTURE 目录树注释）：
#   基地要的字段（max_hp / attack / defense / 攻速 / 射程 / hp_regen_percent）全在 UnitData 里，
#   它的专属性是**行为**不是数据 → 不建 BaseData；
#   塔有两个 UnitData 里没有的字段：**建造费用**与**占地半径** → 建 TowerData。
class_name TowerData
extends UnitData

@export_group("建造")
# 建造费用（金币）。**塔价的唯一出处** —— 不进 Economy（那是对局经济常量：开局金币 / 抽卡 / 刷新），
# 更不在 UI 里写字面量（draw_panel 曾经把抽卡费硬编码 3 处，第四刀才收拢到 Economy）。
@export var build_cost: int = 100
# 占地半径（像素）：放置时与其它单位做**距离检查**（不重叠才允许放）。
# 必须与 scenes/units/tower.tscn 里 BodyShape 的 CircleShape2D.radius 一致 —— 自检 T1 守这条。
@export var build_radius: float = 30.0

# 【塔升级 / 拆除】（第十六刀批 3）—— 升级链与价格**都写在数据里** ✓ 代码里不写死任何塔名 ✓
#   `upgrade_to` 指向下一级白板 → 升级 = **换白板 + 重算属性**（复用 UnitStats.setup ✓ 不另开等级系统 ✓）
#   `upgrade_cost` 为 0 或 `upgrade_to` 为空 = 这座塔已是顶级（不能升 ✓）
@export var upgrade_to: TowerData
@export var upgrade_cost: int = 0
# 拆除退款比例（占 build_cost 的几成 ✓ war3 惯例 0.6~0.75）
@export_range(0.0, 1.0) var sell_ratio: float = 0.6
