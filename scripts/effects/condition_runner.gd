# scripts/effects/condition_runner.gd
# 【批 12 新增】条件效果的**共用行为对象** —— 与 UnitStats / UnitSkills / AuraEmitter 同款。
#
# 【为什么要有它】批 12 之前，条件的评估只在 hero.gd 与 enemy.gd 里各写了一份 ✗，
#   塔 / 兵 / 基地**根本没有检查点** → 它们白板上的 conditional_effects 与天赋卡的条件**永不触发** ✗。
#   抽成共用对象之后，**五类单位走同一条**（与「属性容器对谁都一样」这个既定模型对齐 ✓）。
#
# 【分工】本文件只做 I/O：取数（单位白板 / 天赋卡）、写容器、触发重算、管理计数与 latch；
#   模式怎么判全在 ConditionalEffect 的纯函数里 ✓（可无头断言 ✓ 这里不写第二份判定 ✗）。
class_name ConditionRunner
extends RefCounted

var host: Node2D = null
var counts: Dictionary = {}          # trigger → 累计计数（REPEAT / CHARGE 用）
var reset_acc: Dictionary = {}       # "trigger:param" → SECONDS 复位计时
var latch: Dictionary = {}           # "trigger:param" → 已触发过 on_max（KEEP_STACKS 用）
var _gate_on: Dictionary = {}        # gate key → 已满足（**TOGGLE 的上升沿**用它 ✓ 免得每次重算都跑动作 ✗）
var oneshot_keys: Array = []         # 攻击前写下的一次性 dmg:* key（用完即清）
# 【批 34-T】临时 buff：key(ce.uid()) → 剩余秒数 ✓ 到期删容器 key ✓
var buff_timers: Dictionary = {}
# 【批 34-T】每效果独立冷却：key → 剩余秒数 ✓
var cd_acc: Dictionary = {}
var alive_time: float = 0.0

func setup(h: Node2D) -> void:
	host = h

# ---------- 取数 ----------
func _unit_data() -> Resource:
	if host == null or not host.has_method("unit_data"):
		return null
	return host.unit_data()

# 天赋卡（cards ∪ removed_cards：移除 = 收起，效果仍在 ✓ 与 UnitStats.collect_sources 同一口径 ✓）
# 归属玩家（⚠️ 五类单位的字段名**不统一** ✗：兵/塔/基地/怪是 `owner_peer_id` ✓、英雄也有 ✓、基地是 `peer_id` ✓）
#   【首版踩的坑】直接调 `host.unit_owner_id()` ✗ —— 英雄**没有**这个方法 ✗ → 卡列表恒空 ✓
#   → Y11（卡的条件效果）与 Z48 当场变红 ✓ 就是这条 ✓；`GameManager.get_player()` 也不存在 ✗ → 用 `players.get()` ✓
func _owner_peer() -> int:
	if host == null:
		return -1
	if host.has_method("unit_owner_id"):
		return int(host.unit_owner_id())
	for f in ["owner_peer_id", "peer_id", "hero_owner_id"]:
		if f in host:
			return int(host.get(f))
	return -1

func _talent_cards() -> Array:
	var p = GameManager.players.get(_owner_peer())
	if p == null or p.talent_slot == null:
		return []
	var out: Array = []
	out.append_array(p.talent_slot.cards)
	out.append_array(p.talent_slot.removed_cards)
	return out

func _sources() -> Array:
	var out: Array = []
	var d := _unit_data()
	if d != null and "conditional_effects" in d:
		out.append({"conds": d.conditional_effects, "from_card": false, "card_id": ""})
	for c in _talent_cards():
		if c != null and c.conditional_effects != null and not c.conditional_effects.is_empty():
			out.append({"conds": c.conditional_effects, "from_card": true, "card_id": String(c.id)})
	return out

func _full_counts() -> Dictionary:
	return counts

func _container() -> Dictionary:
	return host.active_effects if host != null and "active_effects" in host else {}

# 【迁移用】alive_time 以**宿主自己的**为准 ✓（兵/塔/基地/英雄/怪都有这个字段 ✓）
#   → 迁移前后「存活秒数」的语义一字不差 ✓ 不会因为 runner 从 0 开始数而漂移 ✗
func _alive() -> float:
	if host != null and "alive_time" in host:
		return float(host.alive_time)
	return alive_time

func _hp_ratio() -> float:
	if host != null and host.has_method("hp_ratio"):
		return host.hp_ratio()
	if host != null and "current_hp" in host and "max_hp" in host:
		return 1.0 if float(host.max_hp) <= 0.0 else clampf(float(host.current_hp) / float(host.max_hp), 0.0, 1.0)
	return 1.0

func _recalc() -> void:
	if host != null and host.has_method("recalculate_stats"):
		host.recalculate_stats()

# ---------- 对外入口 ----------
func tick(delta: float) -> void:
	alive_time += delta
	_tick_timed_buffs(delta)
	_evaluate([EffectCondition.TriggerType.TIME_AFTER], 0.0)
	_check_resets(delta)

# 【批 34-V】**免死判定** ✓（用户规则：不会死 ✓ 免疫这一击 ✓ 然后回血 ✓）
#   返回 > 0 = 触发免死 ✓ 回血比例（调用方据此回血 ✓）；返回 0 = 不触发 ✓
#   冷却复用 `cd_acc` ✓（每效果独立 ✓）；冷却中**不触发** ✗
func try_lethal_guard(incoming: float) -> float:
	if host == null or not is_instance_valid(host):
		return 0.0
	var hp := float(host.get("current_hp")) if host.get("current_hp") != null else 0.0
	if hp - incoming > 0.0:
		return 0.0   # 这一击打不死 ✓ 不触发 ✓
	for s in _sources():
		for ce in s["conds"]:
			if ce == null or float(ce.near_death_heal) <= 0.0:
				continue
			var gk: String = String(ce.uid()) + ":guard"
			if float(ce.cooldown) > 0.0 and float(cd_acc.get(gk, 0.0)) > 0.0:
				continue   # 冷却中 ✓
			if float(ce.cooldown) > 0.0:
				cd_acc[gk] = float(ce.cooldown)
			print("【免死】", ce.description if ce.get("description") != null else "", " 触发 ✓ 回血比例 ", ce.near_death_heal)
			return float(ce.near_death_heal)
	return 0.0

# 【批 34-T】临时 buff 计时 ✓ + 冷却计时 ✓（到期 → 删容器 key 并重算 ✓）
func _tick_timed_buffs(delta: float) -> void:
	var dirty := false
	for k in buff_timers.keys():
		var left := float(buff_timers[k]) - delta
		if left <= 0.0:
			buff_timers.erase(k)
			var c := _container()
			if c != null and c.has(k):
				c.erase(k)
				dirty = true
		else:
			buff_timers[k] = left
	for k in cd_acc.keys():
		var left2 := float(cd_acc[k]) - delta
		if left2 <= 0.0:
			cd_acc.erase(k)
		else:
			cd_acc[k] = left2
	if dirty:
		_recalc()

# 血量变化（**掉血与回血都走这里** ✓ TOGGLE 的「回到 50% 以上要消失」全靠它 ✓）
func notify_hp(prev_ratio: float) -> void:
	_evaluate([EffectCondition.TriggerType.HP_BELOW], prev_ratio)

# 事件到来：先加计数，再评估（事件类用 stepped / 层数算 ✓）
func notify_event(trigger: int, filter_value: String = "") -> void:
	counts[trigger] = int(counts.get(trigger, 0)) + 1
	_evaluate([trigger], 0.0)

# ★ 攻击前钩子（第 11 次就暴击的唯一实现路径 ✓）：CHARGE 的普攻计数 + 一次性修正器**在这一击之前**写好
# 【攻击前钩子】DamagePipeline.strike/strike_raw 在**结算之前**调它 ✓ —— 这是「第 11 次普攻就暴击」的唯一实现路径 ✓
#   技能不走这里 ✗（技能用 SKILL_CAST 那个计数 ✓ 由 SkillBook 上报 ✓）—— 免得不填 is_skill 的调用点把技能也数成普攻 ✓
func before_attack(is_skill: bool = false) -> void:
	if is_skill:
		return
	notify_event(EffectCondition.TriggerType.DAMAGE_DEALT, "basic")

# 从单位上取它的条件 runner（没有就返回 null ✓ —— 这样伤害层不必知道谁有谁没有 ✓）
static func of(unit) -> ConditionRunner:
	if unit == null or not is_instance_valid(unit) or not unit.has_method("condition_runner"):
		return null
	return unit.condition_runner()

# 打完这一击 → 撤掉一次性修正器（否则后面每次普攻都暴击）
func consume_oneshot() -> void:
	if oneshot_keys.is_empty():
		return
	for k in oneshot_keys:
		DamagePipeline.clear_modifiers(host, String(k))
	oneshot_keys.clear()

func clear_all() -> void:
	var c := _container()
	for k in c.keys():
		var s := String(k)
		if s.begins_with("gate:") or s.begins_with("rep:") or s.begins_with("chr:"):
			c.erase(k)
	for k in oneshot_keys:
		DamagePipeline.clear_modifiers(host, String(k))
	oneshot_keys.clear()
	counts.clear()
	reset_acc.clear()
	latch.clear()

# 【迁移用】只跑 TOGGLE 那一趟 ✓ 由**重算**调用 ✓（卡的增删 / 血量变化都会走到重算 ✓）
#   为什么单独抽出来：英雄的卡条件原来在 `_recalculate_stats` 里先清后建 ✓ 迁过来就调这个 ✓
func sync_toggles() -> void:
	if host == null or not is_instance_valid(host):
		return
	if DebugSwitches.disable_condition_triggers:
		return
	_sync_gates()          # 只同步 ✅ 不 _recalc ✓（调用方就在重算里 ✓ 再重算就递归 ✗）

# TOGGLE 那一趟（**不改容器之外的东西、也不触发重算** ✓）
#   ⚠️ 为什么单独抽：英雄的 `_recalculate_stats` 会调 `sync_toggles()` ✓ 而它在重算**内部** ✓
#   若这一趟最后又 `_recalc()` → 回到 `recalculate_stats` → **无限递归** ✗（首版就是这样 ✓ Y11/Y12 当场红 ✓）
#   → 约定：`_sync_gates` 只改容器并返回「有没有变」✓ 要不要重算由**调用方**决定 ✓
func _sync_gates() -> bool:
	if host == null or not is_instance_valid(host):
		return false
	if DebugSwitches.disable_condition_triggers:
		return false
	var c := _container()
	var sources := _sources()
	var fresh := ConditionalEffect.gate_entries(sources, c, _hp_ratio(), _alive(), counts)
	var changed := false
	for k in c.keys():
		var ks := String(k)
		if (ks.begins_with("gate:") or ks.begins_with("card:")) and not fresh.has(ks):
			c.erase(k)
			_gate_on.erase(ks)        # 门关了 → 清掉上升沿标记 ✓（下次再满足还会跑一次动作 ✓）
			changed = true
	for k in fresh.keys():
		if not c.has(k) or c[k] != fresh[k]:
			c[k] = fresh[k]
			changed = true
		# ★ **上升沿**才跑动作 ✓：TOGGLE 每次重算都会写一遍 ✓ 若每次发钱就成印钞机 ✗
		if not _gate_on.has(k):
			_gate_on[k] = true
			for s in sources:
				for ce in s["conds"]:
					if ce != null and ce.gate_uid(bool(s["from_card"]), String(s.get("card_id", ""))) == k:
						_run_actions(ce)
	return changed

# ---------- 评估 ----------
func _evaluate(triggers: Array, prev_value: float) -> void:
	# 【护栏】关掉条件触发 → 一律不评估 ✓（⚠️ 这条是**护栏跑出来的**：首版漏了它 ✓
	#   结果 Z129/Z130 在 conditions 护栏下**照样通过** ✗ —— 等于新引擎绕过了护栏 ✓ 框架直接报 MISMATCH ✓）
	if DebugSwitches.disable_condition_triggers:
		return
	if host == null or not is_instance_valid(host):
		return
	var c := _container()
	var changed := false
	var sources := _sources()
	# 【批 34-T】**带持续时间的临时 buff** ✓ 自己的通道 ✓（不走 ONCE/TOGGLE ✗ —— 卡来源会被判成 TOGGLE ✗ 就错了）
	#   用户规则 ✓：受伤触发 ✓ 重复触发**刷新时间** ✓ 冷却中**不触发也不刷新** ✓
	for s in sources:
		for ce in s["conds"]:
			if ce == null or float(ce.buff_duration) <= 0.0:
				continue
			if not triggers.has(ce.trigger):
				continue
			var tk: String = String(ce.uid())
			if float(ce.cooldown) > 0.0 and float(cd_acc.get(tk, 0.0)) > 0.0:
				continue   # 冷却中 ✓ 不触发 ✓
			if not c.has(tk):
				c[tk] = ce.effects.duplicate()
				_run_actions(ce)
			if float(ce.cooldown) > 0.0:
				cd_acc[tk] = float(ce.cooldown)
			buff_timers[tk] = float(ce.buff_duration)   # 已存在 → **刷新时间** ✓
			changed = true
	var hp := _hp_ratio()
	var now_alive := _alive()
	# ① ONCE（单位来源 = INHERIT→ONCE ✓ 显式 ONCE 也算 ✓）
	for s in sources:
		if bool(s["from_card"]):
			continue                      # 卡来源的 INHERIT 是 TOGGLE ✓ 不在这里
		for t in triggers:
			var now_value := EffectCondition.current_value(t, hp, now_alive, counts)
			var hits := ConditionalEffect.once_hits(s["conds"], c, t, prev_value, now_value)
			for ce in hits:
				if c.has(ce.uid()):
					c[ce.uid()].append_array(ce.effects)
				else:
					c[ce.uid()] = ce.effects.duplicate()
				_run_actions(ce)          # ONCE 触发一次 → 动作也跑一次 ✓
				changed = true
	# ② TOGGLE（先清后建 ✓ 判据是 mode，**不再是来源** ✓）
	if _sync_gates():
		changed = true
	# ③ REPEAT / CHARGE（按计数补齐层 key ✓ 幂等 ✓）
	for s in sources:
		for ce in s["conds"]:
			if ce == null:
				continue
			var m: int = ce.resolved_mode(bool(s["from_card"]))
			if m != ConditionalEffect.Mode.REPEAT and m != ConditionalEffect.Mode.CHARGE:
				continue
			var key_id := "%d:%.6f" % [ce.trigger, ce.trigger_param]
			var cnt := int(counts.get(ce.trigger, 0))
			if m == ConditionalEffect.Mode.CHARGE and ce.reset_event == ConditionalEffect.ResetEvent.SECONDS:
				cnt = int(reset_acc.get(key_id, cnt))
			var want := ConditionalEffect.layer_keys_for(ce, cnt)
			for i in range(want.size()):
				var lk := String(want[i])
				if not c.has(lk):
					# 【批 34-G】**动态概率** ✓：没中 → 这层不加 ✓ 下次事件再掷 ✓（破碎虚空 ✓）
					if not _chance_ok(ce):
						continue
					c[lk] = ce.effects.duplicate()
					_run_actions(ce)          # 每新叠一层 → 动作跑一次 ✓（REPEAT / CHARGE ✓）
					changed = true
			# CHARGE：到上限 → 触发 on_max（latch 保证只触发一次 ✓ CLEAR_ALL 则归零后可再来）
			# ★ `>` 不是 `>=`：**满 10 层的那一击不触发**，第 11 击才触发（用户规格「最多 10 层，第 11 次普攻暴击」✓）
			#   写成 `>=` 会让暴击提前到第 10 击（off-by-one ✗ —— 设计评审时就点过这个坑 ✓）
			if m == ConditionalEffect.Mode.CHARGE and cnt > ce.max_stacks and not latch.has(key_id):
				_trigger_max(ce, key_id, c)
				changed = true
	if changed:
		_recalc()

# 【批 34-G】动态概率判定 ✓ —— `有（计数器×每点）%概率` ✓
#   `chance_counter` 为空 → 一律 true ✓（老数据行为不变 ✓ 零迁移 ✓）
#   掷骰走 `Rng` ✓ —— 联机时只需要 Host 广播种子 ✓ 不用改这里 ✓
func _chance_ok(ce) -> bool:
	if ce == null:
		return true
	# 【批 6.24】**固定概率** ✓（`chance` = 0 表示不设限 ✓）与计数概率**相乘** ✓
	var fixed_p: float = clampf(float(ce.get("chance")), 0.0, 1.0)
	if fixed_p > 0.0 and not Rng.chance(fixed_p):
		return false
	if String(ce.chance_counter) == "":
		return true
	var v := float(_counter_value(String(ce.chance_counter)))
	var p := v * float(ce.chance_per_point)
	if p <= 0.0:
		return false
	return Rng.chance(minf(p, 1.0))

# 读**本单位的归属玩家**身上的计数器 ✓（每玩家独立 ✓ 联机不用同步 ✓）
func _counter_value(name: String) -> int:
	var p = GameManager.players.get(_owner_peer())
	if p == null or p.talent_slot == null:
		return 0
	return p.talent_slot.get_counter(name)

# 到上限：动作（ActionRunner）+ 临时修正器（dmg:*）+ 清空策略
# 跑条件自带的一次性动作（批 13-B ✓）—— ctx 与 ActionRunner 的约定一致 ✓ 目标就是持有者自己 ✓
func _run_actions(ce) -> void:
	if ce == null or ce.actions == null or ce.actions.is_empty():
		return
	ActionRunner.run_all(ce.actions, {"caster": host, "skill": null, "level": 1, "power": 1.0, "targets": [host]})

func _trigger_max(ce, key_id: String, c: Dictionary) -> void:
	# 【解耦 · 2026-10-25】ctx 键从 "host" 改 "caster" ✓ —— 与 _run_actions / ActionRunner 约定一致 ✓
	#   （原来写 "host" ✗ → on_max_actions 里读 caster 的效果拿到 null ✗）
	if not ce.on_max_actions.is_empty():
		ActionRunner.run_all(ce.on_max_actions, {"caster": host, "skill": null, "level": 1, "power": 1.0, "targets": [host]})
	if not ce.on_max_modifiers.is_empty():
		var mk := DamagePipeline.key_of(str(host.get_instance_id()), "charge:" + key_id)
		if DamagePipeline.write_modifiers(host, mk, ce.on_max_modifiers):
			if ce.on_max_modifier_duration <= 0.0:
				oneshot_keys.append(mk)         # 一次性：这一击用完就撤 ✓
	if ce.clear_on_max == ConditionalEffect.ClearMode.CLEAR_ALL:
		for k in ConditionalEffect.existing_layer_keys(c, ce.layer_prefix(true)):
			c.erase(k)
		counts[ce.trigger] = 0
	else:
		latch[key_id] = true                # KEEP_STACKS：层数保留 + 只触发一次 ✓

func _check_resets(delta: float) -> void:
	var do_wave_start := false
	var do_wave_clear := false
	for s in _sources():
		for ce in s["conds"]:
			if ce == null or ce.reset_event == ConditionalEffect.ResetEvent.NONE:
				continue
			match ce.reset_event:
				ConditionalEffect.ResetEvent.SECONDS:
					var kid := "%d:%.6f" % [ce.trigger, ce.trigger_param]
					if ce.reset_param <= 0.0:
						continue
					if not reset_acc.has(kid):
						reset_acc[kid] = 0.0
					reset_acc[kid] = float(reset_acc[kid]) + delta
					if float(reset_acc[kid]) >= ce.reset_param:
						reset_acc[kid] = 0.0
						_do_reset(ce)
				_:
					pass
	# 波次类复位由外部在收到信号时调 on_wave_reset()（事件驱动 ✓ 不在这里轮询）

# 波次开始 / 结束（由单位订阅 EventBus 后转发 ✓）
func on_wave_reset(started: bool) -> void:
	var want: int = ConditionalEffect.ResetEvent.WAVE_STARTED if started else ConditionalEffect.ResetEvent.WAVE_CLEARED
	for s in _sources():
		for ce in s["conds"]:
			if ce != null and ce.reset_event == want:
				_do_reset(ce)

func _do_reset(ce) -> void:
	var key_id := "%d:%.6f" % [ce.trigger, ce.trigger_param]
	counts[ce.trigger] = 0
	reset_acc[key_id] = 0.0
	if ce.rearm_on_reset:
		latch.erase(key_id)
	var c := _container()
	for k in ConditionalEffect.existing_layer_keys(c, ce.layer_prefix(ce.resolved_mode(false) == ConditionalEffect.Mode.CHARGE)):
		c.erase(k)
	_recalc()
