# scripts/skills/skill_book.gd
# 技能书（第十三刀 · 批 2）：**挂在持技能的英雄身上**，管「等级 / 冷却 / 施放 / 到期清理」。
#
# 【为什么叫 skill_book 而不是 skill_manager】它是**每个英雄一本**的数据（等级与冷却都在书上），
#   不是全局管理器 —— 与「数据挂节点、不挂全局」的既有口径一致（对照 HeroProgress 是灵魂、Hero 是身体）。
#
# 【状态放哪】等级 `levels` / 冷却 `cooldowns` / 进行中的持续效果 `_casts` 全在书上（RefCounted，挂英雄节点）。
#   为什么不做进 HeroProgress：那是「灵魂」（等级 / 经验 / 台账），技能冷却属于**这具身体**的运行时状态，
#   与 active_effects 同一个理由（换身体时冷却不该跟着走）。
#
# 【本刀只做 duration > 0】施放 = 写一次 + 起一个 duration 倒计时；到点把 key 删掉。
#   瞬发伤害（duration = 0）需要 DamageEffect 子类，属于另一套机制，本刀不做。
class_name SkillBook
extends RefCounted

# 冷却缩减上限（第十五刀 A4，用户拍板）：再高就能把技能刷成刷屏了
const MAX_CDR := 0.6

var holder: Node2D = null                 # 持有者（技能以它为中心）
var skills: Array[SkillData] = []         # 它会的技能（来自 UnitData.skills）
var levels: Dictionary = {}               # skill_id -> 等级（0 = 未学习）
var cooldowns: Dictionary = {}            # skill_id -> 剩余冷却（秒）
var _casts: Array = []                    # 进行中的持续效果：{uid, targets:Array, remain:float}

# 接线：宿主 + 它的技能清单（.tres 上填）。等级一律从 0（未学习）开始。
func setup(host: Node2D, list: Array) -> void:
	holder = host
	skills = []
	levels.clear()
	cooldowns.clear()
	_casts.clear()
	var used: Dictionary = {}
	for s in list:
		if s != null and s is SkillData:
			var slot: int = s.normalized_slot()
			if s.slot_index != slot:
				push_warning("[SkillBook] %s 的 slot_index=%d 越界，已按 %d 处理" % [s.id(), s.slot_index, slot])
			if used.has(slot):
				push_warning("[SkillBook] 槽位 %d 被 %s 与 %s 同时占用" % [slot, String(used[slot]), s.id()])
			used[slot] = s.id()
			skills.append(s)
			levels[s.id()] = 0
			cooldowns[s.id()] = 0.0

# 接管旧技能书里**同名技能**的等级 / 冷却 / 进行中的持续效果（第十四刀批 2B 的 ADD 模式专用）。
# 【为什么需要它】ADD 模式要重建技能书（原技能 + 附加技能），若只把技能列表搬过来，
#   原技能的**等级会被清零** —— 玩家变身期间就放不出自己练过的技能了（实测踩到：第二次按变身键返回 locked）。
# 只搬同名技能的那些状态；新附加的技能照旧从 0 级开始 ✓
func adopt_from(old: SkillBook) -> void:
	if old == null:
		return
	for s in skills:
		var sid := s.id()
		if old.levels.has(sid):
			levels[sid] = old.levels[sid]
			cooldowns[sid] = old.cooldowns.get(sid, 0.0)
	for c in old._casts:
		if not _casts.has(c):
			_casts.append(c)          # 进行中的持续效果也要接手（否则它们的 key 到期没人删）

# 容器 key：skill:<持有者uid>:<技能id>（与 aura:<...> 前缀分开，互不干扰）
func source_uid() -> String:
	return str(holder.get_instance_id()) if holder != null else "0"

func key_of(sk: SkillData) -> String:
	return "skill:%s:%s" % [source_uid(), sk.id()]

# 信号里用的 id：英雄用 HeroProgress.instance_id（灵魂唯一、换身体不变），其它单位退回节点 id
func owner_id() -> int:
	if holder == null:
		return 0
	var prog = holder.get("hero_progress")
	if prog != null:
		return int(prog.instance_id)
	return int(holder.get_instance_id())

# ---------- 查询 ----------

# 按**槽位索引**找技能（0..SkillData.SLOT_COUNT-1）。越界一律返回 null（与「这个槽是空的」同口径）。
func skill_in_slot(slot: int) -> SkillData:
	if slot < 0 or slot >= SkillData.SLOT_COUNT:
		return null
	for s in skills:
		if s.normalized_slot() == slot:
			return s
	return null

func level_of(slot: int) -> int:
	var sk := skill_in_slot(slot)
	return 0 if sk == null else int(levels.get(sk.id(), 0))

func cooldown_left(slot: int) -> float:
	var sk := skill_in_slot(slot)
	return 0.0 if sk == null else float(cooldowns.get(sk.id(), 0.0))

# 【批 6.24】**重置全部技能冷却** ✓（用户表：`云龙九现：技能命中后，有20%概率立即刷新技能CD` ✓）
#   ⚠️ 只清冷却 ✓ 不动等级 / 技能列表 ✓
#   → `ResetCooldownEffect` 的唯一调用入口 ✓（UI 不许直接调 ✗）
func reset_cooldowns() -> void:
	cooldowns.clear()

# 只重置某一个槽位 ✓（预留 ✓ 目前 `ResetCooldownEffect.only_slot` 会用到 ✓）
func reset_slot_cooldown(slot: int) -> void:
	var sk := skill_in_slot(slot)
	if sk != null:
		cooldowns.erase(sk.id())

# 冷却倍率：读持有者的 COOLDOWN_REDUCTION（池内存小数，0.15 = -15%），**上限 MAX_CDR**。
# 持有者没接属性层（没有 `stats`，例如兵/塔）→ 1.0（不算缩减，也不报错）✓
func cooldown_scale() -> float:
	if holder == null or not is_instance_valid(holder) or holder.get("stats") == null:
		return 1.0
	var cdr := clampf(float(holder.stats.get_final(StatBlock.StatType.COOLDOWN_REDUCTION)), 0.0, MAX_CDR)
	return 1.0 - cdr

func active_cast_count() -> int:
	return _casts.size()

# 已经花掉的技能点 = Σ(每个技能的 cost × 它的等级)。**返还用**（第十四刀批 2B 永久变身）。
# 【为什么不是「等级之和」】cost 是数据字段（默认 1）；一旦有技能 cost=2，「等级之和」就会**少退**，
#   而且是静默算错 —— 所以要按记录的实际花费算。
func spent_points() -> int:
	var n := 0
	for s in skills:
		n += int(s.cost) * int(levels.get(s.id(), 0))
	return n

# 技能点余额（持有者没实现这两个方法 → 0，即「这个单位没有技能点」）
func points_available() -> int:
	if holder != null and holder.has_method("skill_points_available"):
		return int(holder.call("skill_points_available"))
	return 0

func spend_points(n: int) -> bool:
	if n <= 0:
		return true
	if holder != null and holder.has_method("spend_skill_points"):
		return bool(holder.call("spend_skill_points", n))
	return false

# ---------- 施放 ----------

func can_cast(slot: int, aim: Dictionary = {}) -> bool:
	return cast_block_reason(slot, aim) == ""

# 不能施放的原因（空串 = 可以）。UI / 自检 / 日志统一看这一个口径，不要在别处再判一遍。
func cast_block_reason(slot: int, aim: Dictionary = {}) -> String:
	var sk := skill_in_slot(slot)
	if sk == null:
		return "no_skill"
	if int(levels.get(sk.id(), 0)) <= 0:
		return "locked"
	if float(cooldowns.get(sk.id(), 0.0)) > 0.0:
		return "cooling"
	# 变身期间拒绝第二次变身（第十四刀批 2B）：走 has_method 问持有者，**不让 SkillBook 认识 Hero**
	if holder != null and holder.has_method("is_transforming") and holder.is_transforming():
		return "transforming"
	# 需要瞄准的三类：没有瞄准数据一概不能放（UI 还没确认落点/目标）
	if sk.target_mode != SkillData.TargetMode.SELF and not _aim_ready(sk, aim):
		return "no_aim"
	# POINT / DIRECTION：**不要求有主目标**（属性类在这两类里没有主目标，载荷由行为实例承担）。
	#   但如果既没有目标、又没有行为效果，那就是「放了也没事发生」→ 当成 no_effect 明确报出来。
	if sk.target_mode == SkillData.TargetMode.POINT or sk.target_mode == SkillData.TargetMode.DIRECTION:
		if sk.actions.is_empty():
			return "no_effect"
		return ""
	if _query_targets(sk, aim).is_empty():
		return "no_target"
	return ""

# 瞄准数据够不够（UNIT 要有单位；POINT / DIRECTION 要有落点）
func _aim_ready(sk: SkillData, aim: Dictionary) -> bool:
	match sk.target_mode:
		SkillData.TargetMode.UNIT:
			var t = aim.get("target")
			return t != null and is_instance_valid(t)
		SkillData.TargetMode.POINT, SkillData.TargetMode.DIRECTION:
			return aim.has("point")
	return true

# 施放：筛选范围内目标 → 逐个写容器 → 进冷却 → 记一条「进行中的持续效果」。
# 返回 {ok, reason, slot, skill, targets, uid, level} —— 自检直接断言这个字典，不用猜。
func cast_slot(slot: int, aim: Dictionary = {}) -> Dictionary:
	var sk := skill_in_slot(slot)
	var why := cast_block_reason(slot, aim)
	var out: Dictionary = {"ok": false, "reason": why, "slot": slot, "level": level_of(slot)}
	if sk != null:
		out["skill"] = sk.id()
	if why != "":
		return out
	# 护栏开关（默认关，见 debug_switches.gd）：**只挡「真正施放」**，不挡上面那段「为什么不能放」的判定 ——
	#   否则 Z10（未学习 → locked）会被连带挡掉，护栏就分不清「机制没了」和「原因判定变了」。
	if DebugSwitches.disable_skill_cast:
		out["reason"] = "guardrail"
		return out
	var targets := _query_targets(sk, aim)
	var uid := key_of(sk)
	# 同一个技能重复施放（duration 比冷却长时可能发生）：**先把上一次写出去的 key 撤掉**，
	# 否则上一次的目标如果不在这次的范围里，就会永久挂着那个 key。
	_remove_cast(uid)
	var effects := sk.scaled_effects(level_of(slot))
	var written := 0
	for t in targets:
		if EffectWriter.write(t, uid, effects):
			written += 1
	# 行为类效果：**属性先写（持续），行为后执行（一次性）**。
	# 顺序的理由：行为可能打死目标（伤害）或生成新单位（召唤）——先写属性保证「持续效果」落在活着的目标上；
	# 行为失败也不影响已经写好的属性。目标集合两者共用（技能那一次查询的结果）。
	# 【技能自带伤害修正器】（批 10）：写进**施法者自己**的容器 ✓（例：受伤增加 20% ✓）。
	#   ⚠️ 它跟 `effects` 不是一回事 ✗：effects 是**属性效果**（写 `skill:*` ✓），这里是**伤害结算修正**（写 `dmg:*` ✓）。
	#   到期/死亡清理走同一套 `_casts` ✓ 只是记的 key 多一个 ✓（见下面三处 cleanup ✓）
	var dmg_key := ""
	if not sk.damage_modifiers.is_empty() and holder != null and is_instance_valid(holder):
		dmg_key = uid + ":dmg"
		DamagePipeline.write_modifiers(holder, dmg_key, sk.damage_modifiers)
	var action_results: Array = []
	if not sk.actions.is_empty():
		action_results = ActionRunner.run_all(sk.actions, _make_ctx(sk, slot, targets, aim, false))
	out["actions"] = action_results
	var acted := false
	for r in action_results:
		if r is Dictionary and bool(r.get("ok", false)):
			acted = true
	if written == 0 and not acted:
		# 一件都没做成（目标没有容器、行为也没成功）→ 不进冷却、不算释放
		out["reason"] = "no_effect"
		return out
	cooldowns[sk.id()] = sk.level_cooldown(level_of(slot)) * cooldown_scale()
	if written > 0:
		# 只有**写进了属性**才需要「到期删除」；纯行为类技能（伤害 / 召唤）没有要撤的东西。
		_casts.append({"uid": uid, "targets": targets, "remain": sk.duration, "dmg_key": dmg_key})
	# 【批 12-C】释放技能成功 → 给施法者上报 SKILL_CAST（「释放技能后」这个触发靠它累加 ✓）
	var _cr := ConditionRunner.of(holder)
	if _cr != null:
		_cr.notify_event(EffectCondition.TriggerType.SKILL_CAST, sk.id())
	out["ok"] = true
	out["reason"] = ""
	out["targets"] = targets
	out["written"] = written
	out["uid"] = uid
	EventBus.skill_cast.emit(owner_id(), slot, sk.id())
	EventBus.skill_cooldown_changed.emit(owner_id(), slot, float(cooldowns[sk.id()]), sk.level_cooldown(level_of(slot)))
	return out

# 学习 / 升级：花技能点。返回 {ok, reason, level, slot}（reason: no_skill / max_level / no_points）
# **天生会**（第十五刀批次 C）：把技能直接置到某个等级，**不花技能点**。
# 【给谁用】没有「技能点 / 学习 UI」的持有者 —— 怪（`auto_cast_skills`）：白板上写了就是它天生会的 ✓
# 英雄不用这条（英雄走 learn_or_upgrade，要花点 ✓）
func learn_innate(slot: int, level: int = 1) -> bool:
	var sk := skill_in_slot(slot)
	if sk == null:
		return false
	levels[sk.id()] = clampi(level, 1, sk.max_level)
	return true

# 把白板上所有技能都设成天生会（等级 1）—— 怪的开局调用
func learn_all_innate(level: int = 1) -> void:
	for i in range(SkillData.SLOT_COUNT):
		learn_innate(i, level)

func learn_or_upgrade(slot: int) -> Dictionary:
	var sk := skill_in_slot(slot)
	var out: Dictionary = {"ok": false, "slot": slot}
	if sk == null:
		out["reason"] = "no_skill"
		return out
	var lv := level_of(slot)
	out["skill"] = sk.id()
	out["level"] = lv
	if lv >= sk.max_level:
		out["reason"] = "max_level"
		return out
	if not spend_points(sk.cost):
		out["reason"] = "no_points"
		return out
	levels[sk.id()] = lv + 1
	out["ok"] = true
	out["reason"] = ""
	out["level"] = lv + 1
	EventBus.skill_learned.emit(owner_id(), slot, sk.id(), lv + 1)
	return out

# ---------- 每帧 ----------

func tick(delta: float) -> void:
	# 冷却递减（所有技能一起走）
	for k in cooldowns.keys():
		if float(cooldowns[k]) > 0.0:
			cooldowns[k] = maxf(0.0, float(cooldowns[k]) - delta)
	# 持续效果到期 → 把 key 从目标身上删掉
	var keep: Array = []
	for c in _casts:
		c["remain"] = float(c["remain"]) - delta
		if float(c["remain"]) > 0.0:
			keep.append(c)
			continue
		for t in c["targets"]:
			if is_instance_valid(t):
				EffectWriter.remove(t, String(c["uid"]))
		if String(c.get("dmg_key", "")) != "" and holder != null and is_instance_valid(holder):
			DamagePipeline.clear_modifiers(holder, String(c["dmg_key"]))
	_casts = keep

# 死亡 / 移出场景：把所有进行中的持续效果立刻撤掉（与光环 clear_all 同一个理由）
func clear_all() -> void:
	for c in _casts:
		for t in c["targets"]:
			if is_instance_valid(t):
				EffectWriter.remove(t, String(c["uid"]))
		if String(c.get("dmg_key", "")) != "" and holder != null and is_instance_valid(holder):
			DamagePipeline.clear_modifiers(holder, String(c["dmg_key"]))
	_casts.clear()

func _remove_cast(uid: String) -> void:
	var keep: Array = []
	for c in _casts:
		if String(c["uid"]) == uid:
			for t in c["targets"]:
				if is_instance_valid(t):
					EffectWriter.remove(t, uid)
			if String(c.get("dmg_key", "")) != "" and holder != null and is_instance_valid(holder):
				DamagePipeline.clear_modifiers(holder, String(c["dmg_key"]))
			continue
		keep.append(c)
	_casts = keep

# 本次施放要作用到哪些单位。**属性类与行为类共用这一批目标**（ActionRunner 的 ctx.targets 就是它）。
#   SELF      → 施法者自己
#   UNIT      → **点中的那个单位**（还要满足 target_filter 与射程）
#   POINT / DIRECTION → **空**：这两类的载荷由 `actions` 生成的行为实例承担（每周期各自再查范围内目标），
#                        属性类效果在这两类里没有「主目标」可写 —— 这是刻意的口径，避免与行为实例重复判定。
#   FRIENDLY / ENEMY（非 UNIT）→ TargetQuery 按 range 圈一批
func _query_targets(sk: SkillData, aim: Dictionary = {}) -> Array:
	if holder == null or not is_instance_valid(holder):
		return []
	if sk.target_mode == SkillData.TargetMode.UNIT:
		var t = aim.get("target")
		if t == null or not is_instance_valid(t) or not TargetQuery.is_unit(t):
			return []
		if not _filter_ok(sk, t):
			return []
		if (t as Node2D).global_position.distance_to(holder.global_position) > sk.range:
			return []
		return [t]
	if sk.target_mode == SkillData.TargetMode.POINT or sk.target_mode == SkillData.TargetMode.DIRECTION:
		return []
	match sk.target_filter:
		SkillData.TargetFilter.SELF:
			return [holder]
		SkillData.TargetFilter.FRIENDLY:
			return TargetQuery.in_range(holder, sk.range, true, true)
		SkillData.TargetFilter.ENEMY:
			return TargetQuery.in_range(holder, sk.range, false, false)
	return []

# 单个目标是否满足技能的阵营要求（SELF 只认施法者自己）
func _filter_ok(sk: SkillData, target) -> bool:
	match sk.target_filter:
		SkillData.TargetFilter.SELF:
			return target == holder
		SkillData.TargetFilter.FRIENDLY:
			return TargetQuery.matches_side(target, true)
		SkillData.TargetFilter.ENEMY:
			return TargetQuery.matches_side(target, false)
	return false

# 行为类效果的上下文（单一构造点）：属性类与行为类共用同一批目标，另外把瞄准数据原样带给行为实例
#（投射物要方向、持续 AOE 要落点；行为实例每周期 tick 时用 same_shape = true 再构造一份）
func _make_ctx(sk: SkillData, slot: int, targets: Array, aim: Dictionary, tick: bool) -> Dictionary:
	var caster = holder if (holder != null and is_instance_valid(holder)) else null
	return {
		"caster": caster,
		"skill": sk,
		"level": level_of(slot),
		"power": sk.level_power(level_of(slot)),
		"targets": targets,
		"mode": sk.target_mode,
		"aim_point": aim.get("point", caster.global_position if caster != null else Vector2.ZERO),
		"aim_direction": aim.get("direction", Vector2.RIGHT),
		"aim_target": aim.get("target", null),
		"tick": tick,
	}
