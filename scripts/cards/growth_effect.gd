# scripts/cards/growth_effect.gd
# 成长效果：每级给某个属性加成长值。玩家可选「补齐」（从 1 级算起）或不补齐（从获得那一级算起）。
# 父类 CardEffect 提供目标维度（target_scope / target_type / target_unit_id）。
class_name GrowthEffect
extends CardEffect

@export var growth_stat_type: StatBlock.StatType = StatBlock.StatType.STR  # 成长作用于哪个属性（力/敏/智）
# 固定值成长：每级把 growth_value 直接加进基础属性。
# 百分比成长：growth_value 填「百分数点数」（10 = 每级 +10%），累进值进 (属性, source_uid) 桶。
# 与 StatModifierEffect 语义完全一致：点数输入，除以 100 只在 StatBlock 出口做，台账存原始点数。
@export var value_type: CardEffect.ValueType = CardEffect.ValueType.FLAT
@export var growth_value: float = 0.0                                      # 每级成长值
@export var growth_retroactive: bool = false                               # true=补齐（从 1 级算起）；false=只从获得的那一级算起
