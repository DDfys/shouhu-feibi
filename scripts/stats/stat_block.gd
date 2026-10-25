# scripts/stats/stat_block.gd
# 公共属性模块：英雄 / 兵 / 塔 / 基地共用，英雄是第一个使用者。
# 只做属性计算，不含任何战斗逻辑，也不认识卡牌、等级、经验。
#
# 【属性层 vs 伤害结算层 —— 两层正交，不要混】
#   属性层（本文件）：力敏智 / 攻防 / 血 / 攻速 / 移速 / 射程等属性加成。入口只有 apply()。
#   伤害结算层（第十三步才做）：「对 Boss 伤害 +10%」「受到 Boss 伤害 -10%」「暴击」「穿甲」
#     这类条件性修正。它不改变属性值，只改变伤害结算那一步的结果。
#   禁止把「对 Boss 伤害」这类条件修正塞进 StatType —— 那需要独立的条件修正器机制。
class_name StatBlock
extends RefCounted

# ★ StatType 的唯一定义处。其它模块（CardEffect 子类等）引用这里，不要再各自定义一份。
# 前 12 项是「真实属性」，可以进 _base / _flat / _percent / _final；
# 后 2 项是「伪属性」，只允许出现在 CardEffect 的输入里，绝不写入任何存储结构。
enum StatType {
	MAX_HP,              # 生命上限
	HP_REGEN,            # 生命恢复（每秒）
	ATTACK,              # 攻击
	DEFENSE,             # 护甲（减免见 armor_reduction()）
	MOVE_SPEED,          # 移动速度
	ATTACK_SPEED,        # 攻击速度（次/秒，上限见 ATTACK_SPEED_CAP）
	ATTACK_RANGE,        # 攻击距离
	SKILL_DAMAGE,        # 技能伤害加成（池内存小数：0.15 = +15%）
	COOLDOWN_REDUCTION,  # 冷却缩减（池内存小数：0.15 = -15%）
	STR,                 # 力量
	AGI,                 # 敏捷
	INT,                 # 智力
	ALL_STATS,           # 伪属性：严格等于「力 + 敏 + 智」三者，不随新属性扩张
	PRIMARY_ATTR,        # 伪属性：运行时解析成 unit_context.primary_attr
	# ---------- 批 13-A：常见 RPG 属性（**追加在末尾** ✓ 上面 14 个的编号一个都没动 ✓ 老数据零迁移 ✓）
	CRIT_CHANCE,        # 暴击率（池内存小数：0.25 = 25% ✓ 与 SKILL_DAMAGE 同口径 ✓）
	CRIT_DAMAGE,        # 暴击伤害加值（0.5 = 暴击时 ×1.5 ✓ 与 DamageModifier 的 CRIT_DAMAGE 相加 ✓）
	LIFESTEAL,          # 吸血（0.2 = 造成伤害的 20% 回血 ✓）
	DODGE,              # 闪避（0.15 = 15% 完全免伤 ✓）
	# ---------- 批 34：天赋包需要的新属性（**追加末尾** ✓ 上面 18 个编号一个没动 ✓ 老数据零迁移 ✓）
	#   ⚠️ 修炼速度 **不做** ✗ —— 用户说那是新卡组专属计数 ✓ 语义未定不猜 ✗
	EXP_GAIN,           # 经验获取（池内存小数：0.6 = +60% ✓ 与 SKILL_DAMAGE 同口径 ✓）
	PHYSICAL_PEN,       # 物理穿透（0.1 = +10% ✓ 与 DamageModifier 的穿透**相加** ✓ 上限 100% ✓）
	MAGIC_PEN,          # 法术穿透（同上 ✓ 目前伤害不分物理/法术 → 两者都计入同一个穿透 ✓ 将来分类型只改结算 ✓）
	# ---------- 批 34-I：武学系统的修炼速度（用户 2026-10-23 解禁 ✓「这已经有武学了」✓）
	#   语义（用户表备注原文 ✓）：每次增加**修炼计数**时，额外 +N；**固定值** ✓ 不可重复触发 ✓ 不享受其它加成 ✓
	#   用途：武学卡的「修炼值」增长 = 基础增长 + 修炼速度 ✓（击杀+1 / 波次结算+10 的那个基础 ✓）
	TRAINING_SPEED,
	# ---------- 批 34-M（用户 2026-10-23 定义 ✓）
	#   天赋上限 = **能放多少张天赋卡** ✓（= `TalentSlot.max_slots + bonus_slots` ✓；用户确认「卡槽上限=天赋上限」✓ 打错字 ✓）
	TALENT_CAP,
	#   幸运 ✓ 三处影响（用户定义 ✓）：① 彩蛋卡加入天赋池的概率（极微 ✓）② 5 选 1 里 SP/EX 出现率（略微 ✓ 系数 2%/点 ✓）
	#   ③ 写了「需要幸运参与」的天赋效果概率（目前没有这种卡 ✓ 预留 ✓）；正式版正常 5~8 点 ✓ 10+ 算高 ✓
	LUCK,
	# ---------- 批 34-O（用户表里的「特殊属性」✓ 一批全加 ✓）
	#   最终伤害：**增伤区** ✓ 与 DamageModifier.MULTIPLY **同区相加** ✓（`最终伤害+10%` ✓）
	FINAL_DAMAGE,
	#   受伤减免：**减伤** ✓ 结算最后一步乘 (1 - 减免) ✓ 上限 90%（防无敌 ✗）✓（`受伤减免20%` ✓）
	DAMAGE_REDUCTION,
	#   固定穿透：**直接削防御值** ✓ 在百分比穿透之后减 ✓（`固定穿透+50` ✓）
	FIXED_PEN,
	# 【批 6.18】**进攻怪**（用户 2026-10-24：**永久生效 ✓ 同区相加 ✓** —— 50×2 + 10 = **110%** ✓）
	#   进攻怪数量：每波怪**数量** +N ✓（固定值 ✓）
	ENEMY_COUNT,
	#   进攻怪强度：每波怪**属性** ×(1 + Σ百分比) ✓（百分比区 ✓ 同区相加 ✓）
	ENEMY_STRENGTH,
	# 【批 6.20】击杀金币 ✓（每次击杀额外 +N 金币 ✓ 固定值 ✓ 用户表：`击杀金币+50` ✓）
	KILL_GOLD,
}

# ---------- 描述工具（UI 用，单一来源 ✓）----------
# 属性名：属性面板、技能详情、建造详情都用这一份，不要在 UI 里各写一张表 ✓
static func stat_display_name(stat: int) -> String:
	match stat:
		StatType.MAX_HP: return "生命上限"
		StatType.HP_REGEN: return "生命恢复"
		StatType.ATTACK: return "攻击"
		StatType.DEFENSE: return "防御"
		StatType.MOVE_SPEED: return "移速"
		StatType.ATTACK_SPEED: return "攻速"
		StatType.ATTACK_RANGE: return "射程"
		StatType.SKILL_DAMAGE: return "技能伤害"
		StatType.COOLDOWN_REDUCTION: return "冷却缩减"
		StatType.STR: return "力量"
		StatType.AGI: return "敏捷"
		StatType.INT: return "智力"
		StatType.ALL_STATS: return "全属性"
		StatType.PRIMARY_ATTR: return "主属性"
		StatType.CRIT_CHANCE: return "暴击率"
		StatType.CRIT_DAMAGE: return "暴击伤害"
		StatType.LIFESTEAL: return "吸血"
		StatType.DODGE: return "闪避"
		StatType.EXP_GAIN: return "经验获取"
		StatType.PHYSICAL_PEN: return "物理穿透"
		StatType.MAGIC_PEN: return "法术穿透"
		StatType.TRAINING_SPEED: return "修炼速度"
		StatType.TALENT_CAP: return "天赋上限"
		StatType.LUCK: return "幸运"
		StatType.FINAL_DAMAGE: return "最终伤害"
		StatType.DAMAGE_REDUCTION: return "受伤减免"
		StatType.FIXED_PEN: return "固定穿透"
		StatType.ENEMY_COUNT: return "进攻怪数量"
		StatType.ENEMY_STRENGTH: return "进攻怪强度"
		StatType.KILL_GOLD: return "击杀金币"
	return "属性%d" % stat

# 比例型属性：池里存的是**小数**（0.15 = +15% ✓ 见上面注释）→ 显示要 ×100 ✓
static func is_ratio_stat(stat: int) -> bool:
	return stat == StatType.SKILL_DAMAGE or stat == StatType.COOLDOWN_REDUCTION \
		or stat == StatType.CRIT_CHANCE or stat == StatType.CRIT_DAMAGE \
		or stat == StatType.LIFESTEAL or stat == StatType.DODGE \
		or stat == StatType.EXP_GAIN or stat == StatType.PHYSICAL_PEN or stat == StatType.MAGIC_PEN   # 批 34：三个新的也都是小数 ✓

# 【解耦 · 2026-10-25 蓝图A】白板字典的**唯一构造点** ✓ —— 原来三份手写字典
#   （unit_stats / hero / enemy 各一份）「加新属性要改四处、少一处运行期崩」✗ 收敛到这里：
#   规则 = 全部**真实属性**键先置 0（伪属性 ALL_STATS / PRIMARY_ATTR 不进白板 ✓ 与原手写字典一致 ✓）
#   → 拷白板 7 键 → merge extra（英雄的力敏智+成长 / 台账追溯等）。
#   → 以后新增 StatType 只改枚举 + stat_display_name ✓ 这里零维护 ✓
static func base_stats_from(data: UnitData, extra: Dictionary = {}) -> Dictionary:
	var out: Dictionary = {}
	for st in StatType.values():
		if is_concrete(st):
			out[st] = 0.0
	if data != null:
		out[StatType.MAX_HP] = data.max_hp
		out[StatType.ATTACK] = data.attack
		out[StatType.DEFENSE] = data.defense
		out[StatType.MOVE_SPEED] = data.move_speed
		out[StatType.ATTACK_SPEED] = data.attack_speed
		out[StatType.ATTACK_RANGE] = data.attack_range
	for k in extra:
		out[k] = extra[k]
	return out

# ALL_STATS 展开成哪几个（严格三个，扩张新属性时不要动这里）
const ALL_STATS_EXPAND := [StatType.STR, StatType.AGI, StatType.INT]

# apply() 的返回结构：**三个池**。调用方靠它区分「加白字」「乘百分比」「加绿字」。
#   base_flat  —— 白字固定值：力敏智换算**之前**加，**会被百分比放大**
#   percent    —— 百分比桶（已除 100 存小数），按 source_uid 分桶
#   bonus_flat —— 绿字固定值：百分比**之后**加，**不吃百分比**
const OUT_BASE_FLAT := "base_flat"
const OUT_PERCENT := "percent"
const OUT_BONUS_FLAT := "bonus_flat"
const OUT_BASE_PERCENT := "base_percent"   # 【批 34】白字百分比（`基础X+50%` ✓）

# unit_context 的 key（纯数据快照，统一用 make_context() 构造，不要在别处手写 key）
const CTX_BASE_STATS := "base_stats"
const CTX_PRIMARY_ATTR := "primary_attr"
const CTX_UNIT_TYPE := "unit_type"
const CTX_UNIT_ID := "unit_id"
const CTX_OWNER_PEER := "owner_peer_id"
const CTX_SOURCE_PEER := "source_peer_id"
# 存活秒数（第十二刀）。**当前没有效果读它**（TIME_AFTER 的触发判定直接用节点自己的 alive_time），
# 放进快照是**给将来的「按时间缩放 / 随存活时间成长」类效果留的**，不要在别处再存一份。
const CTX_ALIVE_TIME := "alive_time"
# 【批 34-I】**这张卡的层数** ✓（由调用方放进 context ✓ —— stat_block **不依赖 GameManager** ✗ 更干净 ✓）
#   用途：「攻击力+（层数*500）」✓ 层数 = 该武学卡的修炼值/100 ✓ 非武学卡 = 0 ✓
const CTX_CARD_LAYERS := "card_layers"

# ---- 百分比数值约定 ----
# CardEffect 里 PERCENT 一律填「百分数点数」：999 表示 +999%。
# 除以 100 只发生在计算器出口（_calc），.tres 与台账一律保存原始点数。
const PERCENT_POINT := 100.0

# ---- 力敏智换算规则（设计文档给定）----
const HP_PER_STR := 20.0            # 1 力量 = +20 生命
const HP_REGEN_PER_STR := 0.1       # 1 力量 = +0.1 生命恢复/秒
const ARMOR_PER_AGI := 0.5          # 1 敏捷 = +0.5 护甲
const ATTACK_SPEED_PER_AGI := 0.01  # 1 敏捷 = +1% 攻速
const SKILL_DAMAGE_PER_INT := 0.01  # 1 智力 = +1% 技能伤害
const CDR_PER_INT := 0.005          # 1 智力 = +0.5% 冷却缩减
const ATTACK_PER_PRIMARY := 1.0     # 主属性每点 = +1 攻击
const ARMOR_CONST := 50.0           # 护甲减免 = 护甲 / (护甲 + 50)
const ATTACK_SPEED_CAP := 5.0       # 攻速上限（次/秒）

# 「**无主属性**」的合法哨兵：兵 / 塔没有力敏智，所以换算项恒为 0（塔的 base_stats 里根本没有
# STR / AGI / INT 三个键，convert_attributes 读出来就是 0.0）。
# 为什么要有这个名字：第六刀的坑就是「非法值被静默跳过而没人发现」——
#   HeroData.primary_attr 写成 0（= MAX_HP）时「主属性每点 +1 攻」整段失效，
#   表现是力量照涨、攻击一动不动；P1 现在守磁盘上的 .tres。
#   兵 / 塔传本常量是**明确的「没有」**，不是「随便填了个非法值」。
const NO_PRIMARY_ATTR := -1


var _base_flat: Dictionary = {}   # 白字固定值池（不分桶）：力敏智换算之前加
# 【批 34】**白字百分比池**（`基础全属性+50%` = 白字 ×1.5 ✓ 动态 ✓）—— 与绿字百分比池分开 ✓ 互不串 ✓
var _base_percent: Dictionary = {}   # 不分桶 ✓ 因为「同名一律相加」✓ 不需要按来源分开算
var _percent: Dictionary = {}     # 百分比桶：source_uid(String) -> { StatType: float }（存小数）
var _bonus_flat: Dictionary = {}  # 绿字固定值池（不分桶）：百分比之后加，不吃百分比
var _base: Dictionary = {}        # 最近一次计算的白字（基础值 + 白字固定值，再经力敏智换算）
var _final: Dictionary = {}       # 最近一次计算的最终值

# ---------- unit_context（纯数据快照，不是节点引用）----------

# base_stats 传「白板基础值」（已含等级成长 / 台账追溯，但**力敏智换算之前** —— 换算现在在 recalculate 里做）。
# 注意：计算器**不读这个字段**（_matches / _calc 都不看它），它只是快照 / 调试用。
static func make_context(base_stats: Dictionary, primary_attr: int, unit_type: int,
		unit_id: String = "", owner_peer_id: int = 0, source_peer_id: int = 0,
		alive_time: float = 0.0) -> Dictionary:
	return {
		CTX_BASE_STATS: base_stats,
		CTX_PRIMARY_ATTR: primary_attr,
		CTX_UNIT_TYPE: unit_type,
		CTX_UNIT_ID: unit_id,
		CTX_OWNER_PEER: owner_peer_id,
		CTX_SOURCE_PEER: source_peer_id,
		CTX_ALIVE_TIME: alive_time,
	}

# 百分数点数 → 小数比例。PERCENT 换算的**唯一出口**（.tres 与台账一律存原始点数）。
static func points_to_ratio(points: float) -> float:
	return points / PERCENT_POINT

# 真实属性 vs 伪属性（伪属性绝不进入存储结构）
static func is_concrete(stat: int) -> bool:
	return stat != StatType.ALL_STATS and stat != StatType.PRIMARY_ATTR

# 把「输入侧属性」展开成真实属性数组 —— ALL_STATS / PRIMARY_ATTR 的**唯一展开点**。
# 返回 [] 表示静默失效：兵/塔碰到力敏智类伪属性，或主属性非法。
# 计算器（_calc）与台账写入（HeroProgress）都走这里，避免两处各写一套展开规则。
static func expand_stat(stat: int, unit_context: Dictionary) -> Array:
	var unit_type: int = int(unit_context.get(CTX_UNIT_TYPE, -1))
	match stat:
		StatType.ALL_STATS:
			if unit_type != UnitData.UnitType.HERO:
				return []
			return ALL_STATS_EXPAND.duplicate()
		StatType.PRIMARY_ATTR:
			if unit_type != UnitData.UnitType.HERO:
				return []
			var pa: int = int(unit_context.get(CTX_PRIMARY_ATTR, -1))
			if pa != StatType.STR and pa != StatType.AGI and pa != StatType.INT:
				return []
			return [pa]
		_:
			if not is_concrete(stat):
				return []
			return [stat]

# ---------- 统一入口：过滤 + 计算 ----------

# 对外只有这一个「计算」入口：第一行就过滤，调用方不可能忘记。
#   被过滤掉 → 返回 {}；
#   通过     → 返回 {base_flat: {...}, percent: {...}, bonus_flat: {...}}（percent 已除 100 存小数）。
#              三个字典**可能都是空的**（例如伪属性落在兵/塔身上静默失效），调用方不用特判。
static func apply(effect, unit_context: Dictionary) -> Dictionary:
	if not _matches(effect, unit_context):
		return {}
	return _calc(effect, unit_context)

# 只读谓词：只回答「这条效果能不能作用到这个单位」，不做任何计算。
# 台账等「不产生属性加成」的路径用它复用同一套过滤规则；计算入口仍然只有 apply。
static func targets(effect, unit_context: Dictionary) -> bool:
	return _matches(effect, unit_context)

# 「把一组效果逐条进池」的**唯一实现**：apply → 三个池 → add_base_flat / add_percent / add_bonus_flat。
# 英雄（Hero._apply_source）与「无 HeroProgress 的属性消费者」（UnitStats，塔 / 兵）共用这一处 ——
# 那段循环本来在 hero.gd 里，塔要再来一遍、兵又要一遍，**第九刀收敛到这里**。
# source_uid 是**效果来源**标识（card.id / "<id>.passive"），桶 key 语义见 add_percent：
# 同 uid 相加、不同 uid 相乘。
static func apply_all(block: StatBlock, effects: Array, source_uid: String, unit_context: Dictionary) -> void:
	if block == null or effects == null:
		return
	for e in effects:
		var mods := apply(e, unit_context)
		if mods.is_empty():
			continue   # 被 _matches 过滤掉了（目标维度不匹配 / 目标单位类型不对）
		var base_flat: Dictionary = mods[OUT_BASE_FLAT]
		var pct: Dictionary = mods[OUT_PERCENT]
		var bonus_flat: Dictionary = mods[OUT_BONUS_FLAT]
		for st in base_flat:
			block.add_base_flat(st, base_flat[st])
		for st in pct:
			block.add_percent(st, pct[st], source_uid)
		var base_pct: Dictionary = mods[OUT_BASE_PERCENT]
		for st in base_pct:
			block.add_base_percent(st, base_pct[st])
		for st in bonus_flat:
			block.add_bonus_flat(st, bonus_flat[st])

# ---------- 私有：过滤 ----------

# 过滤 target_scope / target_type / target_unit_id
static func _matches(effect, unit_context: Dictionary) -> bool:
	if effect == null or not (effect is CardEffect):
		return false

	# target_unit_id：非空时只认这个单位
	var want_id: String = str(effect.target_unit_id)
	if want_id != "" and want_id != str(unit_context.get(CTX_UNIT_ID, "")):
		return false

	# target_scope：TEAM 全队都吃；SELF 只吃「来源玩家 == 单位归属玩家」的
	if effect.target_scope == CardEffect.TargetScope.SELF:
		if int(unit_context.get(CTX_OWNER_PEER, 0)) != int(unit_context.get(CTX_SOURCE_PEER, 0)):
			return false

	# target_type
	var unit_type: int = int(unit_context.get(CTX_UNIT_TYPE, -1))
	match effect.target_type:
		CardEffect.TargetType.ALL_UNITS:
			return true
		CardEffect.TargetType.HERO:
			return unit_type == UnitData.UnitType.HERO
		CardEffect.TargetType.SOLDIER:
			return unit_type == UnitData.UnitType.SOLDIER
		CardEffect.TargetType.TOWER:
			return unit_type == UnitData.UnitType.TOWER
		CardEffect.TargetType.BASE:
			return unit_type == UnitData.UnitType.BASE
	return false

# ---------- 私有：计算（ALL_STATS / PRIMARY_ATTR 只在这里展开和解析）----------

static func _calc(effect, unit_context: Dictionary) -> Dictionary:
	var out := {OUT_BASE_FLAT: {}, OUT_PERCENT: {}, OUT_BONUS_FLAT: {}, OUT_BASE_PERCENT: {}}
	if not (effect is StatModifierEffect):
		return out   # GrowthEffect 不产生属性加成（走台账），这里给空结果

	var e: StatModifierEffect = effect
	# 展开唯一走 expand_stat（ALL_STATS → 力/敏/智；PRIMARY_ATTR → 该单位主属性；非法即空）
	var stats_target: Array = expand_stat(e.stat_type, unit_context)
	# 【批 34-I】**层数表达式** ✓：值 = 基础值 + 层数 × per_layer_value ✓（`攻击力+（层数*500）` ✓）
	#   层数由调用方放进 `CTX_CARD_LAYERS` ✓（hero 知道自己这张卡的修炼值 ✓）；没有就是 0 ✓
	var eff_value: float = float(e.value)
	if e.per_layer_value != 0.0:
		eff_value += float(int(unit_context.get(CTX_CARD_LAYERS, 0))) * float(e.per_layer_value)

	# 出口统一换算：百分比把「百分数点数」换成小数（只在这里除 100）；
	# 固定值按 effect.pool 分流 —— BASE 进白字池（换算前加、吃百分比），BONUS 进绿字池（百分比后加、不吃）
	for st in stats_target:
		if e.value_type == CardEffect.ValueType.FLAT:
			if e.pool == StatModifierEffect.ValuePool.BONUS:
				out[OUT_BONUS_FLAT][st] = eff_value
			else:
				out[OUT_BASE_FLAT][st] = eff_value
		else:
			# 【批 34】PERCENT 分两路：apply_to_base = 白字百分比（`基础X+50%` ✓）否则绿字百分比 ✓
			if e.apply_to_base:
				out[OUT_BASE_PERCENT][st] = points_to_ratio(eff_value)
			else:
				out[OUT_PERCENT][st] = points_to_ratio(eff_value)
	return out

# ---------- 输入：加成池 ----------

func clear_modifiers() -> void:
	_base_flat.clear()
	_percent.clear()
	_bonus_flat.clear()
	_base_percent.clear()

# 白字固定值：力敏智换算**之前**加，**会被百分比放大**
func add_base_flat(stat: int, value: float) -> void:
	if not is_concrete(stat):
		return
	_base_flat[stat] = float(_base_flat.get(stat, 0.0)) + value

# 【批 34】白字百分比：白字 × (1+比例) ✓ 动态（每次重算都按当前白字算 ✓）
#   与绿字百分比**分开存** ✓ —— `基础全属性+50%` 改白字 ✓ `全属性+50%` 改绿字 ✓ 两者互不串 ✓
func add_base_percent(stat: int, ratio: float) -> void:
	if not is_concrete(stat):
		return
	_base_percent[stat] = float(_base_percent.get(stat, 0.0)) + ratio

# 绿字固定值：百分比**之后**加，**不吃百分比**
func add_bonus_flat(stat: int, value: float) -> void:
	if not is_concrete(stat):
		return
	_bonus_flat[stat] = float(_bonus_flat.get(stat, 0.0)) + value

# 百分比按 source_uid 分桶（桶 key = (stat_type, source_uid)）。
# 这里的 source_uid 是「**效果来源**」标识，调用方传 card.id：
#   同名卡 → 同一个桶 → 同一属性**相加**；不同卡 → 不同桶 → **相乘**。
# 注意别和台账的 instance_uid（卡实例级唯一标识）混用，两者语义不同。
func add_percent(stat: int, value: float, source_uid: String) -> void:
	if not is_concrete(stat):
		return
	var bucket: Dictionary = _percent.get(source_uid, {})
	bucket[stat] = float(bucket.get(stat, 0.0)) + value
	_percent[source_uid] = bucket

# ---------- 力敏智换算（必须在卡牌加成之前做，产物属于「基础值」）----------

# 纯函数：把力敏智换算进派生属性，返回新的字典（可反复调用，不会叠加两次）。
# 只有 primary_attr 给「每点 +1 攻击」；三属性各自的效果都生效。
# attr_override：换算**用什么力敏智**。recalculate 会传「最终力敏智」（含百分比的那份）——
#   力量 264 就该给 264 攻击，这是 War3 的算法，也是 DESIGN「加成属性由基础属性计算」的意思。
#   不传则退回 base_stats 里那份（向后兼容，单独调用本函数时可用）。
static func convert_attributes(base_stats: Dictionary, primary_attr: int, attr_override: Dictionary = {}) -> Dictionary:
	var out: Dictionary = base_stats.duplicate()
	var str_v := float(attr_override.get(StatType.STR, out.get(StatType.STR, 0.0)))
	var agi_v := float(attr_override.get(StatType.AGI, out.get(StatType.AGI, 0.0)))
	var int_v := float(attr_override.get(StatType.INT, out.get(StatType.INT, 0.0)))

	out[StatType.MAX_HP] = float(out.get(StatType.MAX_HP, 0.0)) + HP_PER_STR * str_v
	out[StatType.HP_REGEN] = float(out.get(StatType.HP_REGEN, 0.0)) + HP_REGEN_PER_STR * str_v
	out[StatType.DEFENSE] = float(out.get(StatType.DEFENSE, 0.0)) + ARMOR_PER_AGI * agi_v
	out[StatType.SKILL_DAMAGE] = float(out.get(StatType.SKILL_DAMAGE, 0.0)) + SKILL_DAMAGE_PER_INT * int_v
	out[StatType.COOLDOWN_REDUCTION] = float(out.get(StatType.COOLDOWN_REDUCTION, 0.0)) + CDR_PER_INT * int_v
	# 攻速：按「基础攻速」的百分比放大，不是直接加数值
	out[StatType.ATTACK_SPEED] = float(out.get(StatType.ATTACK_SPEED, 0.0)) * (1.0 + ATTACK_SPEED_PER_AGI * agi_v)

	# primary_attr 非法（含 NO_PRIMARY_ATTR）→ **只跳过这一行**「主属性每点 +1 攻」；
	# 上面那 6 条力敏智换算不受它影响 —— 但兵 / 塔的 base_stats 里没有 STR/AGI/INT，
	# 所以整段换算对它俩恒为 0（这就是「塔传什么 primary_attr 都不会重演第六刀」的原因）。
	if primary_attr == StatType.STR or primary_attr == StatType.AGI or primary_attr == StatType.INT:
		# 用**最终主属性**换算（override 优先）
		out[StatType.ATTACK] = float(out.get(StatType.ATTACK, 0.0)) \
			+ ATTACK_PER_PRIMARY * float(attr_override.get(primary_attr, out.get(primary_attr, 0.0)))

	return out

# ---------- 计算 ----------

# 计算顺序固定：
#   a) 基础值
#   b) + 白字固定值（pool = BASE）
#   c) 力敏智各自 × 百分比桶 → **力敏智最终值**
#   d) 用【力敏智最终值】做换算 → 产物加到派生属性的白字上（换算唯一入口 convert_attributes）
#   e) 派生属性 × 百分比桶
#   f) + 绿字固定值（pool = BONUS）
#   g) = 最终值（攻速夹上限）
# 百分比同 uid 相加、不同 uid 独立乘算。只遍历「真实属性」——伪属性绝不进入 _base / _final。
#
# 【为什么 c 在 d 之前（第六刀修正）】换算吃的是**最终力敏智**：力量 264 就该给 264 攻击。
#   旧顺序把换算放在百分比之前，结果「+999% 全属性」只改了力敏智的显示数字，
#   对攻/血/防/攻速**零影响** —— 炎帝与纳兰嫣然的 PRIMARY_ATTR 百分比等于废卡。
func recalculate(base_stats: Dictionary, primary_attr: int) -> void:
	# a) + b)
	var whitening: Dictionary = base_stats.duplicate()
	for stat in StatType.values():
		if not is_concrete(stat):
			continue
		var w: float = float(whitening.get(stat, 0.0)) + float(_base_flat.get(stat, 0.0))
		# 【批 34】白字百分比：在白字上 ×(1+比例) ✓ 换算与显示都用它 ✓（`基础全属性+50%` ✓）
		w *= 1.0 + float(_base_percent.get(stat, 0.0))
		whitening[stat] = w

	# c) 力敏智最终值 = 白字 × 自己的桶 + 绿字固定值。力敏智不参与换算，但**它们的最终值**
	#    就是换算的输入 —— 所以这里必须把绿字固定值也加上，否则 BONUS 池的 +力量会凭空消失。
	var attrs := {}
	for st in [StatType.STR, StatType.AGI, StatType.INT]:
		attrs[st] = _apply_percent(st, float(whitening.get(st, 0.0))) + float(_bonus_flat.get(st, 0.0))

	# d) 换算的输入是 attrs（最终力敏智）；产物写进 _base 的派生属性 —— 所以
	#    get_base() 读到的攻/血**已含换算产物**（War3 语义：主属性带来的攻击算白字）
	_base = convert_attributes(whitening, primary_attr, attrs)

	# e) + f) + g)
	_final.clear()
	for stat in StatType.values():
		if not is_concrete(stat):
			continue
		if attrs.has(stat):
			_final[stat] = attrs[stat]   # 力敏智：最终值在 c) 已经算好
			continue
		var v := _apply_percent(stat, float(_base.get(stat, 0.0)))
		v += float(_bonus_flat.get(stat, 0.0))
		_final[stat] = _clamp_stat(stat, v)

# 「某属性 × 它自己的百分比桶」
func _apply_percent(stat: int, v: float) -> float:
	# 【批 34 · 用户拍板】「同名加成**一律相加**」✓ —— 两张卡都 +50% 全属性 = **+100%** ✓（原来是异卡相乘 ✗）
	#   ⚠️ 只改**同一个乘区内部** ✓ —— 跨区（暴击 × 伤害）**仍然相乘** ✓ 那是另一套逻辑（damage_pipeline）✓
	var total := 0.0
	for uid in _percent.keys():
		var bucket: Dictionary = _percent[uid]
		total += float(bucket.get(stat, 0.0))
	return v * (1.0 + total)

func _clamp_stat(stat: int, value: float) -> float:
	# 攻速有上限，防止堆敏捷失控
	if stat == StatType.ATTACK_SPEED:
		return clampf(value, 0.0, ATTACK_SPEED_CAP)
	return value

# ---------- 读数（白字 / 绿字 / 最终值）----------

func get_base(stat: int) -> float:
	return float(_base.get(stat, 0.0))

# 最终值 = 白字 ×（自己那一份百分比）+ 换算产物 + 绿字固定值，攻速夹上限。
# 战斗层读的就是它（Hero._refresh_combat_copies / 面板显示）。
func get_final(stat: int) -> float:
	return float(_final.get(stat, 0.0))

# 绿字 = 最终值 - 白字。
# 白字 = 基础值 + 白字固定值(BASE池) + **力敏智换算产物**（War3 语义：主属性带来的攻/血算白字）；
# 绿字 = 力敏智百分比带来的那部分 + 派生属性百分比的放大 + BONUS 池固定值。
# 面板按 War3 惯例两者都显示，形如「力 264 (+240)」。
func get_bonus(stat: int) -> float:
	return get_final(stat) - get_base(stat)

# 一次性拿全部最终值（调试 / 自检用；战斗层按需单取，不要每帧拷整份）
func get_final_all() -> Dictionary:
	return _final.duplicate()

# 护甲减免 = 护甲 / (护甲 + 50)，用最终护甲算
func get_armor_reduction() -> float:
	return armor_reduction(get_final(StatType.DEFENSE))

static func armor_reduction(armor: float) -> float:
	return armor / (armor + ARMOR_CONST)