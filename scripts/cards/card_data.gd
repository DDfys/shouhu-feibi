# scripts/cards/card_data.gd
class_name CardData
extends Resource

# 稀有度枚举，编辑器里会显示为下拉菜单
enum Rarity { R, SR, SSR, UR, SP, EX }

@export var id: String                       # 唯一ID，如 "xiaoyan"
@export var card_name: String                # 显示名称，如 "萧炎"
# 【批 34-F】卡片词条 ✓（用户表的「卡片词条」列 ✓ 例：["入口卡","江湖系列"] / ["江湖系列","武功秘籍"] ✓）
#   用途：解锁规则按分类判定 ✓（「任意一本武学秘籍」✓）+ 随机给卡按标签筛 ✓
@export var tags: Array[String] = []
@export var series: SeriesData                   # 所属系列，如 "斗破苍穹"
@export var rarity: Rarity = Rarity.R        # 稀有度
@export var is_occupying: bool = true        # true=占1格，false=不占格
@export var effect_text: String              # 效果描述（表格「效果描述」列 ✓ 显示用文本 ✓）
# 【批 6.31】表格「**效果**」列的**原文** ✓（用户 2026-10-25：效果前面的字是写给玩家看的 ✓ 要显示 ✓）
#   ⚠️ 与 `effect_text` 不同 ✗：`effect_text` 是「效果描述」列（风味文案 ✓）
#   这个才是「效果」列——「绝世武功5元一本：随机获得一本武功秘籍…」这种**规则说明** ✓
@export var source_effects_text: String = ""
@export var effects: Array[CardEffect] = []  # 这张卡挂载的效果，可挂多个；让卡变成「效果盒子」
# 带条件的部分（第十二刀）：条件不满足时**不生效**，满足时自动生效、不满足时自动失效
# （**持续判定**，与「单位自己的条件效果」的一次性永久语义不同 —— 见 conditional_effect.gd）。
# 一张卡可以同时有 effects（无条件）与 conditional_effects（有条件）。
@export var conditional_effects: Array[ConditionalEffect] = []

# ---------- 天赋授予技能（第十五刀 15.2）----------
# 【为什么在天赋上】天赋格属于 PlayerData（灵魂侧），**不跟形态走** ✓ ——
#   所以「天赋给技能」与「变身换技能集」是两条正交的来源：形态先铺，天赋最后补空槽（见 Hero._rebuild_skill_book）。
# 授予模式（三档，用户定稿）：
#   APPEND_FREE  —— 加空槽：按自己的 slot_index 落位，被占就找第一个空槽，12 槽全满就跳过（**绝不覆盖**）
#   REPLACE_SLOT —— 替换槽：直接覆盖该槽位上的技能（用于「这张卡换掉你的某个技能」）
#   HIDDEN       —— 被动**不显示**：不占槽、不进技能栏（只登记）
#   PASSIVE      —— 被动**占格但不响应按键**（war3 惯例）：进技能栏的被动区（常亮、不可点、无冷却），
#                   不进技能槽 → 不能按出来；它的 `effects` 会作为**常驻被动**直接进属性来源（见 Hero._collect_effect_sources）
enum SkillGrant { APPEND_FREE, REPLACE_SLOT, HIDDEN, PASSIVE }

@export var skill_grant: SkillGrant = SkillGrant.APPEND_FREE
@export var granted_skills: Array[SkillData] = []

# 天赋授予的**光环**（第十五刀 A2）：给「拥有这张卡的玩家的英雄」多加一个常驻光环 ✓
# 与 `granted_skills` 对称、同一套合并逻辑（都从 `_active_cards` 读，天赋属于灵魂侧、不跟形态走 ✓）。
@export var auras: Array[AuraData] = []

# 卡的**一次性动作**（第十五刀 15.4）：英雄**第一次持有这张卡**时执行一次，之后移除 / 进化都**不回滚**
#   （动作把东西留在世界里 —— 召唤出的单位、永久换掉的白板、已扣的血，都没有撤销接口）。
# 【防重复】已触发台账在**玩家侧**（`TalentSlot.fired_card_actions` ✓ 批 6.34 从英雄侧移过来 ✓）：
#   变身换身体/节点重建不会二次触发 ✓ 且**同一玩家的多个英雄共享一份** ✓（旧版每英雄一份 → 各触发一次 ✗）
# 【为什么是「第一次持有」而不是「抽到的那一刻」】卡可能先抽到、英雄后出生（集合延迟、复活重建）——
#   以英雄为准，两种顺序都只触发一次 ✓。
# 【伤害结算层·第十三章】这张卡带来的**伤害修正器**（对 Boss 伤害 +10% / 暴击 / 穿透 / 反伤 ✓）
#   与 effects 平行 ✓ **不进属性层** ✓（「对 Boss 伤害」不是 StatType ✓ 规格红线 ✓）
@export var damage_modifiers: Array[DamageModifier] = []

@export var actions: Array[ActionEffect] = []
@export var unlock_condition: String = ""    # 解锁条件描述（原表原话 ✓ 显示用）
# 【批次 34-F】结构化解锁规则 ✓（见 unlock_rule.gd）—— 为 null 时回退到下面的 series 老字段 ✓ 零迁移 ✓
@export var unlock_rule: UnlockRule = null
@export var evolution_target: String = ""    # 进化目标卡ID（空则不进化）
@export var series_count: int = 1            # 本卡给系列计数加多少（默认1）
@export var unlock_series: SeriesData      # 解锁条件：需要哪个系列
@export var unlock_series_count: int = 0   # 解锁条件：该系列需要多少张（0=无限制）
@export var icon: Texture2D  # 卡的图片
