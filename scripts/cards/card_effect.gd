# scripts/cards/card_effect.gd
# 可装卸的「积木」基类：只放所有效果共有的字段，具体效果用子类。
#   StatModifierEffect —— 改某个属性多少（绝大多数天赋卡）
#   GrowthEffect       —— 每级给某个属性加成长值（成长卡）
# 天赋卡（CardData.effects）和单位出厂被动（UnitData.passive_effects）都挂它。
# 只描述数据，不含任何战斗逻辑。
class_name CardEffect
extends Resource

# 数值计算方式（StatModifierEffect 与 GrowthEffect 共用，只在这里定义一次）
enum ValueType {
	FLAT,     # 固定值：直接加 value
	PERCENT   # 百分比：value 填「百分数点数」，999 表示 +999%
}

# 维度 1：作用范围（谁的）
enum TargetScope {
	TEAM,  # 全队：所有玩家的单位都吃到
	SELF   # 自己：只有抽到这张卡的玩家的单位吃到
}

# 维度 2：作用目标类型（什么单位）
enum TargetType {
	ALL_UNITS,  # 所有单位（英雄 + 兵 + 塔 + 基地）
	HERO,       # 英雄
	SOLDIER,    # 兵
	TOWER,      # 塔
	BASE        # 基地
}

@export var target_scope: TargetScope = TargetScope.SELF   # 作用范围：全队 / 自己
@export var target_type: TargetType = TargetType.HERO      # 作用目标类型
@export var target_unit_id: String = ""                    # 可选：精确指定某个单位 ID（如 "xiaoyan"），为空则不限制
@export var description: String = ""                       # 显示用文本
