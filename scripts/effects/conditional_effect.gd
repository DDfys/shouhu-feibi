# scripts/effects/conditional_effect.gd
# 「**一组效果 + 一个触发条件**」的组合（第十二刀）。写进 .tres 就能用（单位编辑器里可编辑）。
#
# 【它不是新机制，只是一个写入方】触发之后，它的 effects 被写进单位的
#   `active_effects` 容器（key = 来源 uid），之后与其它来源一样走 StatBlock ——
#   **容器与重算路径都不为它改一行**。
#
# 【两类来源，两种语义（务必分清）】
#   1. **单位自己的条件**（UnitData / HeroData / EnemyData 上的 conditional_effects）：
#      一次性、**永久** —— 跨过阈值就触发，之后不再检查，条件失效（回血）也不撤销。
#      容器 key：`cond:<trigger>:<param>`（不清理）。Boss 阶段 / 残血狂暴 / 限时强化都是这一类。
#   2. **卡带来的条件**（CardData.conditional_effects）：
#      **持续判定** —— 每次重算先清掉 `card:*` 条目再按当前状态重建；条件不成立就失效。
#      容器 key：`card:<card.id>:<trigger>:<param>`。这样「卡被移除 / 进化掉」时它的条件效果
#      自然消失（不需要额外的清理逻辑）。
class_name ConditionalEffect
extends Resource

# ---------- 五种条件语义（批 12）：**数据决定语义**，不再靠来源区分 ----------
# ⚠️ 默认 `INHERIT` 是关键：`INHERIT` = 按来源（单位→ONCE / 卡→TOGGLE）= **逐字保留批 12 之前的行为** ✓
#   → 现有 4 个 .tres 的 7 条条件**一个字节都不用改** ✓（默认若写 ONCE，两张卡的 TOGGLE 会静默变成 ONCE ✗）
enum Mode {
	INHERIT,   # 按来源（单位 = ONCE / 卡 = TOGGLE）—— 默认 ✓ 兼容 ✓
	ONCE,      # 触发一次、永久生效、回血也不撤（Boss 阶段）
	TOGGLE,    # 条件满足就生效、不满足就消失（血线加攻）
	REPEAT,    # 事件计数跨过阈值的整数倍就叠一层（每击杀 100 → +10%）
	CHARGE,    # 每次事件 +1 层、到上限触发 on_max（第 11 次普攻暴击 + 清空）
}

# 达到上限后怎么处理（**两种都要**：CLEAR_ALL = 可反复触发 / KEEP_STACKS = 只触发一次）
enum ClearMode { CLEAR_ALL, KEEP_STACKS }

# 复位事件（REPEAT / CHARGE 共用）：到了就「计数归零 + 解除 latch」——事件驱动、零每帧开销
enum ResetEvent { NONE, WAVE_STARTED, WAVE_CLEARED, SECONDS }

@export var mode: Mode = Mode.INHERIT
# CHARGE：上限层数（层数 = min(count, max_stacks)，单一数字、不漂移）
@export var max_stacks: int = 10
@export var clear_on_max: ClearMode = ClearMode.CLEAR_ALL
# CHARGE 到上限时的**一次性动作**（伤害 / 召唤 / 投射物…，走 ActionRunner）
@export var on_max_actions: Array[ActionEffect] = []
# CHARGE 到上限时的**临时修正器**（暴击这类，走 DamagePipeline.write_modifiers 写 dmg:*）
#   ⚠️ 它不是 ActionEffect（两条不同的类）—— 所以必须**两组字段分开**
@export var on_max_modifiers: Array[DamageModifier] = []
# 0 = **只作用于这一次攻击**（用完即清，「第 11 次就暴击」靠它）；>0 = 持续秒数
@export var on_max_modifier_duration: float = 0.0
@export var reset_event: ResetEvent = ResetEvent.NONE
@export var reset_param: float = 0.0        # SECONDS 用（几秒复位一次）
@export var rearm_on_reset: bool = true     # 复位后能否再次触发 on_max

# 解析出真正生效的 mode（INHERIT → 按来源）
func resolved_mode(from_card: bool) -> int:
	if mode != Mode.INHERIT:
		return mode
	return Mode.TOGGLE if from_card else Mode.ONCE

# TOGGLE 的容器 key（第二段是**来源**，保住「同名卡同阈值合并」与「卡移走即消失」）
# TOGGLE 的容器 key ✓
#   ⚠️ **卡来源保持 `card:` 老格式** ✓（迁移时定的：Y12/Y13/Z48 都是按这个格式断言的 ✓
#      改前缀=零收益+一堆测试改 ✗；`card:` 本身已经能唯一表达「卡的持续条件」✓）
#   单位来源的 TOGGLE 才用新前缀 `gate:uni:` ✓（与 ONCE 的 `cond:` 分开 ✓ 两种判定不打架 ✓）
func gate_uid(from_card: bool, card_id: String = "") -> String:
	if from_card:
		return "card:%s:%s" % [card_id, EffectCondition.key_suffix(trigger, trigger_param)]
	return "gate:uni:%s" % EffectCondition.key_suffix(trigger, trigger_param)

# REPEAT 的**第 n 层** key（每层一个 key → StatBlock 按 uid 分桶 → 叠加免费得到）
func repeat_uid(n: int) -> String:
	return "rep:%s:#%d" % [EffectCondition.key_suffix(trigger, trigger_param), n]

# CHARGE 的**第 n 层** key（与 REPEAT 分开前缀，便于 CLEAR_ALL 一次删干净）
func charge_uid(n: int) -> String:
	return "chr:%s:#%d" % [EffectCondition.key_suffix(trigger, trigger_param), n]

# 本条件的所有层 key 前缀（CLEAR_ALL / 复位时按前缀批量删）
func layer_prefix(is_charge: bool) -> String:
	return ("chr:" if is_charge else "rep:") + EffectCondition.key_suffix(trigger, trigger_param) + ":#"

@export var trigger: EffectCondition.TriggerType = EffectCondition.TriggerType.HP_BELOW
# 阈值。HP_BELOW 填血量百分比（0.5 = 半血）；TIME_AFTER 填秒数。
@export var trigger_param: float = 0.5
# 【批 34-G】**动态概率** ✓（用户写法：「有（武道造诣×2）%概率…」✓）
#   规则：`chance_counter` 为空 → **不受概率限制** ✓（老数据零迁移 ✓）
#   否则：概率 = 该计数器 × chance_per_point ✓（0.02 = 每点 2% ✓）；掷骰走 `Rng` ✓（联机 Host 定序 ✓）
@export var chance_counter: String = ""     # 计数器名："武道造诣" / "荣光" … ✓
@export var chance_per_point: float = 0.0    # 每点多少概率（0.02 = 2% ✓）
# 【批 34-T】**临时 buff** ✓（用户 2026-10-23 拍板 ✓）
#   `buff_duration > 0` → 触发后效果只持续 N 秒 ✓ 到期自动移除 ✓
#   **重复触发 = 刷新时间** ✓（不是叠层 ✗ 用户明确 ✓）
@export var buff_duration: float = 0.0      # 0 = 永久（老行为 ✓ 零迁移 ✓）
# 【批 34-T】**每效果独立冷却** ✓（用户：内置 CD = 这个效果自己的 CD ✓ 不是共享 ✗）
@export var cooldown: float = 0.0           # 0 = 无冷却 ✓（老行为 ✓）
# 【批 6.24】**固定触发概率** ✓（0 = 必触发 ✓ 老行为不变 ✓）
#   用户表：`技能命中后，有20%概率立即刷新技能CD` ✓ → chance = 0.2 ✓
#   ⚠️ 与 `chance_counter`（按计数算概率 ✗）不同 ✓ —— 两者都有时**先算计数概率再乘固定概率** ✓
@export var chance: float = 0.0
# 【批 34-V】**免死** ✓（用户 2026-10-23 规则：英雄**不会死** ✓ 免疫这一击 ✓ 然后**回血** ✓）
#   0 = 不启用 ✓（老行为零迁移 ✓）；> 0 = 会死时触发 ✓ 把这一击伤害改成 0 ✓ 并回复 `最大生命 × 该比例` ✓
#   ⚠️ **不是复活** ✗ —— 复活（死后原地站起来）用户**暂缓** ✓ 未实现 ✗
@export var near_death_heal: float = 0.0
@export var effects: Array[CardEffect] = []
# 【批 13-B】**一次性动作**：条件触发时跑一遍（加金币 / 召唤 / 伤害… ✓ 走 ActionRunner ✓）
#   ⚠️ 与 `effects` 的分工：`effects` 是**写进容器**的持续属性 ✓；`actions` 是**执行一次**的行为 ✓
@export var actions: Array[ActionEffect] = []

# 单位自身条件的容器 key（永久，不清理）
func uid() -> String:
	return "cond:" + EffectCondition.key_suffix(trigger, trigger_param)

# 卡带来的条件的容器 key
#   同名卡同阈值 → 同一个 key（在 StatBlock 的百分比桶里**相加**）
#   不同卡同阈值 → 不同 key（各自独立，互不影响）
static func card_uid(card_id: String, trigger: int, param: float) -> String:
	return "card:%s:%s" % [card_id, EffectCondition.key_suffix(trigger, param)]

# 收集「**当前已满足**」的卡条件 → {uid: Array[CardEffect]}（持续判定，每次重算重建）
# hp_ratio / alive_time 由节点提供（它才知道自己现在多少血、活了多久）。
static func collect_card_entries(cards: Array, hp_ratio: float, alive_time: float) -> Dictionary:
	var out: Dictionary = {}
	for c in cards:
		if c == null or c.conditional_effects == null:
			continue
		for ce in c.conditional_effects:
			if ce == null:
				continue
			if not EffectCondition.is_satisfied(ce.trigger, ce.trigger_param, hp_ratio, alive_time):
				continue
			var key := card_uid(c.id, ce.trigger, ce.trigger_param)
			if out.has(key):
				out[key].append_array(ce.effects)   # 同名卡同阈值 → 合到同一个 uid → 桶里相加
			else:
				out[key] = ce.effects.duplicate()
	return out

# ---------- 条件引擎（**唯一实现**）：单位只负责「容器 + 重算」，判定都在这里 ----------
# 【为什么没有 _fired 标记字典】单位自身条件的容器 key 就是它的身份（cond:<...>），
#   而 cond:* **永不清理** —— 所以「已触发过」= 容器里已经有这个 key，不需要第二份状态。

# 这一跳**新触发了哪些条件**（已触发过的跳过；一击跨多个阈值时**按触发顺序全给**）。
# trigger：只挑这一类的条件（HP_BELOW 在掉血时查、TIME_AFTER 在每秒 tick 时查）。
static func newly_triggered(conds: Array, container: Dictionary, trigger: int,
		prev_value: float, now_value: float) -> Array:
	var candidates: Array = []
	for ce in conds:
		if ce == null or ce.trigger != trigger:
			continue
		if container.has(ce.uid()):
			continue                      # 已触发过 → 单向，不再检查
		candidates.append(ce)
	if candidates.is_empty():
		return []
	var thresholds: Array = []
	for ce in candidates:
		thresholds.append(float(ce.trigger_param))
	var order := EffectCondition.crossed(trigger, prev_value, now_value, thresholds)
	var out: Array = []
	for thr in order:
		for ce in candidates:
			if out.has(ce):
				continue
			if is_equal_approx(float(ce.trigger_param), float(thr)):
				out.append(ce)
				break
	return out

# 把新触发的条件写进容器。**一次写入、永久生效**（正好实现「单向、只触发一次」）。
# 返回写入条数（0 = 什么都没发生，调用方可以据此跳过重算）。
static func write_into(container: Dictionary, triggered: Array) -> int:
	var n := 0
	for ce in triggered:
		var key: String = ce.uid()
		if container.has(key):
			container[key].append_array(ce.effects)     # 同一条条件合并 → 同一个 uid → 桶里相加
		else:
			container[key] = ce.effects.duplicate()
		n += 1
	return n


# ---------- 纯判定（批 12）：可无头断言，不碰任何节点 ----------
# 【为什么放这里】ConditionRunner 只负责「取数 + 写容器 + 重算」；模式怎么判全在本文件 ✓
#   与 EffectCondition（纯数学）同一分工 ✓ node 里不写第二份判定 ✗

# ONCE：这一跳新触发了哪些（**已触发过的跳过** —— 容器里有 uid 就是已触发过）
static func once_hits(conds: Array, container: Dictionary, trigger: int, prev_value: float, now_value: float) -> Array:
	# 【批 14-A 修的真缺口】事件类触发（击杀 / 波次 / 升级 / 释放技能 / 造成伤害 ✓）**不能走 crossed()** ✗：
	#   crossed 是「连续值跨过阈值」✓（血量 / 时间 ✓）；事件类现在是**计数**✓ → 计数**达到**阈值就该触发 ✓
	#   首版没分开 ✗ → 任何「击杀时…」配 ONCE 都**永远不触发** ✗（只有 REPEAT / CHARGE 能吃到事件 ✗）
	if EffectCondition.is_event(trigger):
		var out_ev: Array = []
		for ce in conds:
			if ce == null or ce.trigger != trigger:
				continue
			if ce.resolved_mode(false) != Mode.ONCE:
				continue
			if container.has(ce.uid()):
				continue
			if now_value >= float(ce.trigger_param):
				out_ev.append(ce)
		return out_ev
	var cands: Array = []
	for ce in conds:
		if ce == null or ce.trigger != trigger:
			continue
		if ce.resolved_mode(false) != Mode.ONCE:
			continue
		if container.has(ce.uid()):
			continue
		cands.append(ce)
	return _pick_by_threshold(cands, trigger, prev_value, now_value)

# TOGGLE：本轮**满足**的那些 → {key: effects}（调用方先删旧的 gate:* 再写这批 ✓ 先清后建 ✓）
static func gate_entries(sources: Array, container: Dictionary, hp_ratio: float, alive_time: float,
		counts: Dictionary) -> Dictionary:
	var fresh: Dictionary = {}
	for s in sources:
		var ce_list = s["conds"]
		var from_card: bool = bool(s["from_card"])
		var card_id := String(s.get("card_id", ""))
		for ce in ce_list:
			if ce == null or ce.resolved_mode(from_card) != Mode.TOGGLE:
				continue
			if not EffectCondition.is_satisfied(ce.trigger, ce.trigger_param, hp_ratio, alive_time, counts):
				continue
			var k: String = ce.gate_uid(from_card, card_id)
			if fresh.has(k):
				fresh[k].append_array(ce.effects)
			else:
				fresh[k] = ce.effects.duplicate()
	return fresh

# REMOVE / REPEAT / CHARGE：按**计数**算出该有几层，逐层补齐缺失的 key（幂等 ✓ 重复调用不会多叠 ✓）
#   REPEAT：层数 = floor(count / param)（跨过整数倍就叠一层 ✓）
#   CHARGE：层数 = min(count, max_stacks)（每次事件 +1 层 ✓ 到上限封顶 ✓）
static func layer_keys_for(ce, count: int) -> Array:
	var m: int = ce.resolved_mode(false)
	var layers := 0
	if m == Mode.REPEAT:
		if ce.trigger_param <= 0.0:
			return []
		layers = int(floor(float(count) / ce.trigger_param))
	elif m == Mode.CHARGE:
		layers = mini(count, maxi(1, ce.max_stacks))
	var out: Array = []
	for n in range(1, layers + 1):
		out.append(ce.charge_uid(n) if m == Mode.CHARGE else ce.repeat_uid(n))
	return out

# 容器里属于本条件的层 key（按前缀扫 ✓ 供 CLEAR_ALL / 复位批量删 ✓）
static func existing_layer_keys(container: Dictionary, prefix: String) -> Array:
	var out: Array = []
	for k in container.keys():
		if String(k).begins_with(prefix):
			out.append(String(k))
	return out

# 内部：把「条件列表」按 crossed 的触发顺序挑出来（ONCE 用 ✓，一次跨多个阈值全给 ✓）
static func _pick_by_threshold(cands: Array, trigger: int, prev_value: float, now_value: float) -> Array:
	if cands.is_empty():
		return []
	var thresholds: Array = []
	for ce in cands:
		thresholds.append(float(ce.trigger_param))
	var order := EffectCondition.crossed(trigger, prev_value, now_value, thresholds)
	var out: Array = []
	for thr in order:
		for ce in cands:
			if out.has(ce):
				continue
			if is_equal_approx(float(ce.trigger_param), float(thr)):
				out.append(ce)
				break
	return out

# 清掉容器里所有 card:* 条目。**卡带来的条件效果是持续判定**：每次重算先清、再按当前状态重建
#（条件不成立就自然失效；卡被移除 / 进化掉时它的条目也一并消失）。
# 单位自身的 cond:* **绝不清** —— 那是「触发一次永久生效」的那一类。
static func clear_card_entries(container: Dictionary) -> void:
	for k in container.keys():
		if String(k).begins_with("card:"):
			container.erase(k)
