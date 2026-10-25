# scripts/units/unit_data.gd
# 英雄 / 兵 / 塔 / 基地 的通用白板模板。
# 一张 UnitData = 出厂属性 + 表现 + 出厂自带的被动效果。
# 英雄专属的力敏智与成长值不在这里，见 hero_data.gd（class_name HeroData extends UnitData）。
class_name UnitData
extends Resource

enum UnitType {
	HERO,     # 英雄
	SOLDIER,  # 兵
	TOWER,    # 塔
	BASE      # 基地
}

# 阵营（第十二刀）：**与 UnitType 正交** —— 类型说「这个单位是什么」（职能），阵营说「它站在哪一边」。
# ⚠️ **永远不要把 ENEMY 加进 UnitType**：`CardEffect.TargetType` 引用的是 UnitType，
#    一旦加进去就等于给卡开了「作用于敌方」的口子（ARCHITECTURE §十七 与 §十三的红线）。
# 「我方 vs 友方」不写在这里：那是同一阵营内部的相对关系，靠 owner_peer_id 判断（本地玩家 = 我方）。
enum Faction {
	FRIENDLY,  # 友方（玩家的单位）
	ENEMY      # 敌方（怪物）
}

@export var id: String = ""                                    # 唯一 ID
@export var unit_name: String = ""                             # 显示名称
@export var unit_type: UnitType = UnitType.SOLDIER             # 单位类型
# 阵营。现有玩家单位白板靠默认值 FRIENDLY，不需要改；**怪物白板显式写 ENEMY**。
@export var faction: Faction = Faction.FRIENDLY

@export_group("基础白板属性")
@export var max_hp: float = 100.0                              # 生命上限
@export var attack: float = 10.0                               # 攻击
@export var defense: float = 0.0                               # 防御
@export var move_speed: float = 100.0                          # 移动速度（塔/基地填 0）
@export var attack_speed: float = 1.0                          # 攻击速度（次/秒）
@export var attack_range: float = 50.0                         # 攻击距离
# 生命回复：**相对 max_hp 的每秒回复百分比**（1.0 = 每秒回 1%）。
# 基地用 1.0；英雄 / 兵将来也能用（英雄另有 StatBlock 的 HP_REGEN 绝对值，两者不冲突）。
@export var hp_regen_percent: float = 0.0

@export_group("表现")
@export var model_scene: PackedScene                           # 单位的场景/模型
@export var icon: Texture2D                                    # 图标（UI、图鉴用）

@export_group("出厂自带被动")
# 单位出厂就带的被动效果：种族天赋、塔的基础特效、Boss 狂暴词缀等。
# 不占用天赋格、不依赖抽卡，属于单位的基础定义。
@export var passive_effects: Array[CardEffect] = []

# 出厂自带的**条件效果**（第十二刀）：条件满足后才生效的那部分效果。
# 与 passive_effects 的唯一区别就是「何时生效」：后者无条件，前者要等条件。
# 单位自身条件是**一次性、永久**的（跨过阈值就触发，之后不再检查、回血也不撤销）——
# 与「卡带来的条件效果」（持续判定）是两种语义，见 scripts/effects/conditional_effect.gd。
@export var conditional_effects: Array[ConditionalEffect] = []

# 出厂自带的**光环**（第十三刀）：单位每 0.25 秒把光环效果写进「范围内符合 filter 的单位」的容器，
# 离开范围就删 key；持有者死亡/离场时主动清场（见 scripts/effects/aura_emitter.gd）。
# 与 passive_effects 的区别：那个只作用自己，这个作用范围内的一批单位。
@export var auras: Array[AuraData] = []

# 出厂自带的**主动技能**（第十三刀 · 批 2）：QWER 里 Q/W/R 三槽（E 槽显示被动光环）。
# 技能初始**未学习**（等级 0），要花技能点学习/升级；释放后持续 duration 秒（见 scripts/skills/）。
# 【伤害结算层·第十三章】伤害修正器（对 Boss 伤害 / 暴击 / 穿透 / 反伤…）——
#   **不是属性** ✗ 不写进 StatBlock ✗ 只在伤害结算那一步生效 ✓（规格里的红线 ✓）
@export var damage_modifiers: Array[DamageModifier] = []

@export var skills: Array[SkillData] = []

# **自动施放技能**（第十五刀批次 C）：给**没有键盘**的单位用（怪 / 将来的 AI 单位）。
# 默认 false —— 现有单位一个都不变 ✓；怪只自动放 `target_mode = SELF` 的技能（需要瞄准的三类没有「谁来瞄准」）。
@export var auto_cast_skills: bool = false

# ---------- 命令卡：我能造 / 生产什么（第十五刀 U2-改，war3 式）----------
# 【为什么放在 UnitData 上】war3 里「能造什么」是**单位自己的能力**（建筑的训练列表、农夫的建造列表），
#   不是「基地专用」✗。放进白板之后谁都能造（工程师兵、能生产的小兵、敌方的兵营）→ 任意组装 ✓
#   UI 只遍历这份清单出按钮：**不再扫 data/units 目录、也不再判 `is Base`** ✓
@export var builds: Array[UnitData] = []

# 这个单位**怎么被造出来**（放在产物自己的白板上，而不是靠类名区分 ✓）：
#   QUEUE = 从生产队列里出来（兵）；PLACE = 放到地图上（塔 / 建筑）
enum ProductionMode { QUEUE, PLACE }
@export var production_mode: ProductionMode = ProductionMode.QUEUE
