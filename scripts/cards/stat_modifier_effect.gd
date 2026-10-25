# scripts/cards/stat_modifier_effect.gd
# 数值效果：把某个属性改多少。天赋卡的绝大多数效果都是这一种。
# 父类 CardEffect 提供目标维度（target_scope / target_type / target_unit_id）。
class_name StatModifierEffect
extends CardEffect

# 数值计算方式
# stat_type 可用伪属性：
#   ALL_STATS     —— 力+敏+智（兵/塔没有力敏智 → 静默失效）
#   PRIMARY_ATTR  —— 该单位的主属性（兵/塔没有主属性 → 静默失效）
# 固定值进哪个池（**只对 FLAT 有意义**；PERCENT 一律进百分比桶，不看这个字段）。
#   BASE  —— 白字固定值：力敏智换算**之前**加，**会被百分比放大**（默认；现有卡全是这个）
#   BONUS —— 绿字固定值：百分比**之后**加，**不吃百分比**
# 默认 BASE 是为了让「没写 pool 的老卡」行为完全不变。
enum ValuePool { BASE, BONUS }

@export var stat_type: StatBlock.StatType = StatBlock.StatType.ATTACK  # 作用属性（枚举以 StatBlock 为准）
@export var pool: ValuePool = ValuePool.BASE                           # 固定值进哪个池（见上）
@export var value_type: CardEffect.ValueType = CardEffect.ValueType.FLAT  # 固定值 / 百分比（枚举定义在基类）
# 数值。PERCENT 时填百分数点数（999 = +999%），除以 100 由计算器出口统一做；
# .tres 与台账一律保存原始点数，不要在这里预除。
@export var value: float = 0.0
# 【批 34】PERCENT 时作用在**白字**还是**绿字**：
#   false（默认 ✓ 零迁移）= 绿字百分比：白字 100 + 50% → 绿字 50 ✓（现有全部卡都是这个 ✓）
#   true = **白字百分比**（天赋表里的「基础全属性+50%」✓）：白字本身 ×1.5 ✓ 且**动态**（升级后按新白字重算 ✓）
@export var apply_to_base: bool = false
# 【批 34-I】**层数表达式** ✓：每层额外加多少 ✓（0 = 不用层数 ✓ 零迁移 ✓）
#   例：`攻击力+（层数*500）` → value=0, per_layer_value=500 ✓
@export var per_layer_value: float = 0.0
