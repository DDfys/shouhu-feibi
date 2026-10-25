# scripts/units/hero_data.gd
# 英雄专属模板：在 UnitData 的通用白板之上，补上力/敏/智与每级成长。
# 设计文档：小兵和建筑只有攻防，没有力敏智，也吃不到力敏智加成。
class_name HeroData
extends UnitData

@export_group("英雄属性")
@export var strength: float = 0.0        # 力量（基础值）
@export var agility: float = 0.0         # 敏捷（基础值）
@export var intelligence: float = 0.0    # 智力（基础值）
# 主属性：三属性各自的效果都生效，只有「每点 +1 攻击」归主属性（枚举以 StatBlock 为准）
@export var primary_attr: StatBlock.StatType = StatBlock.StatType.STR

@export_group("每级成长")
@export var str_growth: float = 0.0      # 每级力量成长值
@export var agi_growth: float = 0.0      # 每级敏捷成长值
@export var int_growth: float = 0.0      # 每级智力成长值

@export_group("等级与经验")
@export var max_level: int = 20          # 等级上限（满级后经验不再累加）
@export var xp_base: float = 100.0       # 经验曲线：exp_to_next = xp_base × pow(level, xp_growth)
@export var xp_growth: float = 1.5
