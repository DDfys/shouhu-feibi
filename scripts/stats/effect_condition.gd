# scripts/stats/effect_condition.gd
# 效果**触发条件**（第十二刀）：只回答「**什么时候生效**」，不认识任何具体单位、也不改任何数值。
# 与 CardEffect 的分工：
#   · CardEffect          —— 描述「**改什么**」（属性 / 数值 / 目标维度）
#   · ConditionalEffect   —— 「一条效果 + 一个触发条件」的组合（Resource，可写进 .tres）
#   · EffectCondition     —— 「何时算触发」的纯数学（本文件，enum + static 函数）
#
# 【为什么单独一个文件】触发判定要被 Hero / Tower / Soldier / Enemy / 自检**四处共用**，
#   塞进 card_effect.gd 会让「改什么」与「何时生效」两个概念住进同一个文件；
#   放这里还能做成**纯函数**（无状态），可以单独断言。
# ⚠️ 阈值跨越判定的**唯一实现**就在这里（上一轮它在 Combat.crossed_down）——
#   Combat 已回归「伤害 / 攻击间隔 / 闪白」三件事，不要再往那边加第二份阈值逻辑。
class_name EffectCondition
extends RefCounted

enum TriggerType {
	# ---------- 连续值（用 crossed() 判 ✓ 批 12 之前就有）----------
	HP_BELOW,          # 血量百分比 <= trigger_param（**从高往低**跨过才算触发）
	TIME_AFTER,        # 存活秒数 >= trigger_param（**从低往高**跨过才算触发）
	# ---------- 事件类（离散计数 ✓ 用 stepped() 判 ✓ 批 12 新增）----------
	# 【为什么必须分开】「血量 34% → 19% 同时跨过 33% 与 20%」是**连续跨越** ✓；
	#   「击杀数 4 → 5 跨过 5」是**整数阶跃** ✓ —— 两者的判定式不同 ✓ 所以是**两个判定器一个引擎** ✓。
	WAVE_STARTED,      # 计数：波次开始了几次 ✓
	WAVE_CLEARED,      # 计数：波次结束了几次 ✓
	KILL,              # 计数：击杀了几只 ✓（filter 可限怪的类型 ✓）
	HERO_LEVEL_UP,     # 计数：英雄升了几级 ✓
	SKILL_CAST,        # 计数：放了几个技能 ✓
	DAMAGE_DEALT,      # 计数：造成了几次伤害 ✓（filter 可限普攻 / 技能 ✓）
	# ---------- 批 34-T（用户 2026-10-23 定义 ✓）
	#   受伤：**本单位受到伤害**时计数 ✓（用户：「受到伤害时，临时增加25%全属性，持续9秒」✓）
	DAMAGE_TAKEN,
	# ---------- 批 34-V（用户规则：濒死免死 ✓ 不是复活 ✗）
	#   濒死：这一击会打死时 ✓ 免疫这次伤害 ✓ 然后按比例回血 ✓（`ConditionalEffect.near_death_heal` ✓）
	NEAR_DEATH,
}

# 事件类 = 计数驱动的那些（`crossed()` 对它们**不适用** ✓，一律走 `stepped()`）
const EVENT_TRIGGERS := [TriggerType.WAVE_STARTED, TriggerType.WAVE_CLEARED, TriggerType.KILL,
	TriggerType.HERO_LEVEL_UP, TriggerType.SKILL_CAST, TriggerType.DAMAGE_DEALT, TriggerType.DAMAGE_TAKEN]

static func is_event(trigger: int) -> bool:
	return EVENT_TRIGGERS.has(trigger)

# 触发条件比较用的「当前值」：HP_BELOW 比血比、TIME_AFTER 比存活秒数。
# ⚠️ 存活秒数**由单位节点自己累加**（不是墙钟）：暂停 / 时间缩放 / headless 快跑下都跟游戏时间一致。
# ⚠️ `counts` 是**加在最后**的默认参数 ✓ —— 老的三个调用点（hero / enemy / 自检）一行都不用改 ✗
static func current_value(trigger: int, hp_ratio: float, alive_time: float, counts: Dictionary = {}) -> float:
	match trigger:
		TriggerType.HP_BELOW:
			return hp_ratio
		TriggerType.TIME_AFTER:
			return alive_time
	if is_event(trigger):
		return float(counts.get(trigger, 0))     # 事件类：当前值 = 该事件的累计计数 ✓
	return 0.0

# 条件**当前**是否成立（状态判定）。用于「卡带来的条件效果」：条件不成立就该失效。
# 与 crossed() 的区别：这个是「现在满不满足」，那个是「这一跳有没有跨过去」。
static func is_satisfied(trigger: int, param: float, hp_ratio: float, alive_time: float, counts: Dictionary = {}) -> bool:
	var v := current_value(trigger, hp_ratio, alive_time, counts)
	match trigger:
		TriggerType.HP_BELOW:
			return v <= param
		TriggerType.TIME_AFTER:
			return v >= param
	if is_event(trigger):
		return v >= param
	return false

# 这一跳**跨过了哪些阈值**，按触发顺序排好。**一击跨多个就返回多个**：
#   血量 34% → 19% 会同时返回 0.33 与 0.20，调用方按返回顺序逐个触发（先高后低）。
# 「等于阈值」算跨过（刚好掉到 66% 就该触发那条 66% 的条件）。
# 纯函数、无状态：谁已经触发过、只触发一次，由调用方用标记负责 ——
#   血量会回涨（将来有治疗），只靠「跨过」判定会让同一条条件重复触发。
static func crossed(trigger: int, prev_value: float, now_value: float, thresholds: Array) -> Array[float]:
	var hit: Array[float] = []
	for t in thresholds:
		var thr: float = float(t)
		if trigger == TriggerType.TIME_AFTER:
			if prev_value < thr and now_value >= thr:
				hit.append(thr)
		else:
			if prev_value > thr and now_value <= thr:
				hit.append(thr)
	hit.sort()
	if trigger != TriggerType.TIME_AFTER:
		hit.reverse()   # 血量：从高到低（先触发靠前的那条）
	return hit

# 条件的「身份」后缀：**同 trigger + 同 param = 同一条条件**。
# 单位容器 key 与卡容器 key 都用它，格式见 ConditionalEffect。
static func key_suffix(trigger: int, param: float) -> String:
	return "%d:%.6f" % [trigger, param]

# ---------- 离散判定器（批 12）----------
# 计数从 prev 涨到 now 时，**跨过了几个 n 的整数倍** ✓（0 = 没跨 ✓ 1 = 跨过一个 ✓ 3 = 一次跨过三个 ✓）。
# 【与 crossed() 的分工】crossed 管连续值（血 / 时间 ✓）；这个管事件计数（击杀 / 波次 / 释放… ✓）。
# 「每击杀 100 个叠一层」→ stepped(count, 100) 返回跨过的层数 ✓。
static func stepped(prev_count: int, now_count: int, n: float) -> int:
	if n <= 0.0:
		return 0
	if now_count <= prev_count:
		return 0
	return int(floor(now_count / n)) - int(floor(prev_count / n))
