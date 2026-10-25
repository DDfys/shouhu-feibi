# scripts/combat/damage_pipeline.gd
# 【伤害结算流水线】第三刀只做了 `max(1, 攻 - 防)` ✓；本文件是 ARCHITECTURE 第十三章那条「条件修正器」的落点 ✓
#
# 顺序**固定**（可复现、好断言 ✓）：
#   ① 穿透削防御 → ② 基础 = max(1, 攻 - 防') → ③ 倍率连乘（MULTIPLY ✓）→ ④ 加值（ADD ✓）→
#   ⑤ 暴击判定（CRIT_CHANCE 相加 → 掷一次 ✓ CRIT_DAMAGE → ×(1+Σ) ✓）→ ⑥ 最后再 max(1) ✓
# 返回值带**明细**（base / after_mult / after_add / is_crit ✓）→ 飘字与自检都用它 ✓ 不各自再算一遍 ✓
class_name DamagePipeline
extends RefCounted

const MIN_DAMAGE := 1.0

# 取一个单位身上所有伤害修正器（白板 + 天赋卡 ✓ 与技能/光环同一份口径 ✓）
static func modifiers_of(unit, scope: int) -> Array:
	var out: Array = []
	# 【护栏】关掉伤害修正器 → 一律当没挂 ✓（公式不变、属性不变 ✓ 只是修正器失效 ✓）
	if DebugSwitches.disable_damage_modifiers:
		return out
	if unit == null or not is_instance_valid(unit):
		return out
	# ① 单位白板（五类单位都有 `unit_data()` ✓ U2-改 的统一访问器 ✓）
	var d = unit.unit_data() if unit.has_method("unit_data") else null
	if d != null and "damage_modifiers" in d:
		for m in d.damage_modifiers:
			if m != null and m.scope == scope:
				out.append(m)
	# ② 英雄：天赋格里的卡也能带修正器 ✓（卡是「天赋」不是属性 ✓ 走这条 ✓）
	#   【解耦 · 2026-10-25】按 unit_owner_id() 取**归属玩家**的天赋格 ✓（与 ConditionRunner._talent_cards 同口径 ✓）
	#   原来直读 GameManager.talent_slot（本地玩家）✗ —— 多人时 A 的英雄会吃到 B 的卡 ✗
	if unit.has_method("unit_owner_id") and unit.get("hero_progress") != null:
		var pl = GameManager.players.get(int(unit.unit_owner_id()))
		var owner_slot = pl.talent_slot if pl != null else GameManager.talent_slot
		if owner_slot != null:
			for c in owner_slot.cards:
				if c != null and "damage_modifiers" in c:
					for m in c.damage_modifiers:
						if m != null and m.scope == scope:
							out.append(m)
	# ③ **运行时临时修正器**（技能持续期内挂的 ✓ 批 10）：容器里 `dmg:*` 的值得读 ✓
	out.append_array(container_modifiers(unit, scope))
	return out

# 条件是否成立（**唯一判定处** ✓ 攻击方 / 受击方 / 是否技能 都从这里看 ✓）
static func cond_ok(m: DamageModifier, attacker, victim, is_skill: bool) -> bool:
	match m.cond:
		DamageModifier.Cond.NONE: return true
		DamageModifier.Cond.VICTIM_IS_BOSS: return _is_boss(victim)
		DamageModifier.Cond.VICTIM_IS_ENEMY: return _is_enemy(victim)
		DamageModifier.Cond.VICTIM_IS_BUILDING: return _is_building(victim)
		DamageModifier.Cond.SKILL_ONLY: return is_skill
		DamageModifier.Cond.BASIC_ONLY: return not is_skill
		DamageModifier.Cond.SELF_HP_BELOW: return _hp_ratio(attacker) < m.cond_param
		# 【批 6.21】**受击方**残血 ✓（`对血量低于25%的敌人，伤害提升50%` ✓）
		DamageModifier.Cond.VICTIM_HP_BELOW: return _hp_ratio(victim) < m.cond_param
	return true


# ---------- 运行时临时修正器（批 10）----------
# 【为什么需要它】技能只在**持续期内**给自己挂修正（例：受伤增加 20% ✓）→ 不能写进白板 ✗。
#   容器 key 用 `dmg:<持有者uid>:<技能uid>` ✓（与 `aura:*` / `skill:*` 同一套命名 ✓）。
const KEY_PREFIX := "dmg:"

static func key_of(holder_uid: String, tag: String) -> String:
	return KEY_PREFIX + holder_uid + ":" + tag

# 写进容器的值就是**修正器数组** ✓（`modifiers_of` 会把它读出来 ✓）
static func write_modifiers(unit, key: String, mods: Array) -> bool:
	if unit == null or not is_instance_valid(unit) or mods.is_empty():
		return false
	var c = unit.get("active_effects")
	if c == null or not (c is Dictionary):
		return false
	(c as Dictionary)[key] = mods.duplicate()
	return true

static func clear_modifiers(unit, key: String) -> bool:
	if unit == null or not is_instance_valid(unit):
		return false
	var c = unit.get("active_effects")
	if c == null or not (c is Dictionary):
		return false
	if not (c as Dictionary).has(key):
		return false
	(c as Dictionary).erase(key)
	return true

# 读容器里的修正器（按 scope 过滤 ✓ 与白板/卡那两条来源合并 ✓）
static func container_modifiers(unit, scope: int) -> Array:
	var out: Array = []
	if unit == null or not is_instance_valid(unit):
		return out
	var c = unit.get("active_effects")
	if c == null or not (c is Dictionary):
		return out
	for k in (c as Dictionary).keys():
		if not String(k).begins_with(KEY_PREFIX):
			continue
		var v = (c as Dictionary)[k]
		if not (v is Array):
			continue
		for m in v:
			if m != null and m is DamageModifier and int(m.scope) == scope:
				out.append(m)
	return out

static func _is_boss(n) -> bool:
	if n == null:
		return false
	return bool(n.get("is_boss")) if n.get("is_boss") != null else false

static func _is_enemy(n) -> bool:
	if n == null or not n.has_method("unit_data"):
		return false
	var d = n.unit_data()
	return d != null and int(d.faction) == int(UnitData.Faction.ENEMY)

static func _is_building(n) -> bool:
	if n == null or not n.has_method("unit_data"):
		return false
	var d = n.unit_data()
	if d == null:
		return false
	return int(d.unit_type) == int(UnitData.UnitType.TOWER) or int(d.unit_type) == int(UnitData.UnitType.BASE)

static func _hp_ratio(n) -> float:
	if n == null or n.get("stats") == null or n.get("current_hp") == null:
		return 1.0      # 与 `EffectCondition.hp_ratio()` 同款：算不出来时当**满血** ✓ 不是 0（不是濒死 ✓）
	var mx: float = float(n.stats.get_final(StatBlock.StatType.MAX_HP))
	if mx <= 0.0:
		return 1.0
	return clampf(float(n.current_hp) / mx, 0.0, 1.0)

# 主入口：走「攻防差」（普攻 / 用防御的技能 ✓）
static func resolve(attacker, victim, attack: float, defense: float, is_skill: bool, allow_crit: bool = true) -> Dictionary:
	var out := {"amount": MIN_DAMAGE, "base": 0.0, "is_crit": false, "penetration": 0.0, "mult": 1.0, "add": 0.0}
	var mods: Array = modifiers_of(attacker, DamageModifier.Scope.ATTACKER)
	var vmods: Array = modifiers_of(victim, DamageModifier.Scope.VICTIM)
	# ① 穿透（先削防御 ✓）
	var pen := 0.0
	for m in mods:
		if m.kind == DamageModifier.Kind.PENETRATION and cond_ok(m, attacker, victim, is_skill):
			pen += m.value
	# 【批 34】物理穿透 / 法术穿透**属性**也计入穿透 ✓（目前伤害不分类型 → 两者等价 ✓ 将来分类型只改这里 ✓）
	pen += _stat_of(attacker, StatBlock.StatType.PHYSICAL_PEN) + _stat_of(attacker, StatBlock.StatType.MAGIC_PEN)
	pen = clampf(pen, 0.0, 1.0)
	# 【批 34-O】**固定穿透** ✓ 直接削防御值 ✓ 在百分比穿透之后减 ✓ 不小于 0 ✓
	var fixed_pen: float = _stat_of(attacker, StatBlock.StatType.FIXED_PEN)
	var eff_def: float = maxf(0.0, defense * (1.0 - pen) - fixed_pen)
	# ② 基础
	var base: float = maxf(MIN_DAMAGE, attack - eff_def)
	out["base"] = base
	out["penetration"] = pen
	var dmg := _apply_mods(base, attacker, victim, mods, vmods, is_skill, out, allow_crit)
	out["amount"] = maxf(MIN_DAMAGE, dmg)
	return out

# 另一入口：**无视防御的固定伤害**（技能里 `use_defense = false` 那条 ✓ 与普攻分开 ✓）
static func resolve_raw(attacker, victim, amount: float, is_skill: bool, allow_crit: bool = false) -> Dictionary:
	var out := {"amount": MIN_DAMAGE, "base": amount, "is_crit": false, "penetration": 0.0, "mult": 1.0, "add": 0.0}
	var mods: Array = modifiers_of(attacker, DamageModifier.Scope.ATTACKER)
	var vmods: Array = modifiers_of(victim, DamageModifier.Scope.VICTIM)
	var dmg := _apply_mods(amount, attacker, victim, mods, vmods, is_skill, out, allow_crit)
	out["amount"] = maxf(MIN_DAMAGE, dmg)
	return out

# 倍率 / 加值 / 暴击（两个入口共用 ✓ 只有「基础值怎么来」不同 ✓）
static func _apply_mods(base: float, attacker, victim, mods: Array, vmods: Array, is_skill: bool, out: Dictionary, allow_crit: bool) -> float:
	# 【批 34 · 用户拍板】伤害倍率区**同区相加** ✓（原来连乘 ✗）：+10% 与 +20% → **+30%** ✓
	#   ⚠️ 跨区（暴击 × 倍率）仍然相乘 ✓ 那是下一步 ✓
	var mult_sum := 0.0
	for m in mods:
		if m.kind == DamageModifier.Kind.MULTIPLY and cond_ok(m, attacker, victim, is_skill):
			mult_sum += m.value
	for m in vmods:
		if m.kind == DamageModifier.Kind.MULTIPLY and cond_ok(m, attacker, victim, is_skill):
			mult_sum += m.value
	# 【批 34-O】**最终伤害** ✓ 与 MULTIPLY **同区相加** ✓（用户拍板：同区相加 ✓）
	mult_sum += _stat_of(attacker, StatBlock.StatType.FINAL_DAMAGE)
	var mult := 1.0 + mult_sum
	var add := 0.0
	for m in mods + vmods:
		if m.kind == DamageModifier.Kind.ADD and cond_ok(m, attacker, victim, is_skill):
			add += m.value
	var dmg: float = base * mult + add
	out["mult"] = mult
	out["add"] = add
	# 暴击（只在允许时判定 ✓ 汇总相加 ✓ 掷一次 ✓）
	if allow_crit:
		var chance := 0.0
		var bonus := 0.0
		for m in mods:
			if not cond_ok(m, attacker, victim, is_skill):
				continue
			if m.kind == DamageModifier.Kind.CRIT_CHANCE:
				chance += m.value
			elif m.kind == DamageModifier.Kind.CRIT_DAMAGE:
				bonus += m.value
		# 【批 13-A】属性与修正器**相加**：暴击率 / 暴击伤害都能从白板属性来 ✓ 默认 0 → 行为零变化 ✓
		chance += _stat_of(attacker, StatBlock.StatType.CRIT_CHANCE)
		bonus += _stat_of(attacker, StatBlock.StatType.CRIT_DAMAGE)
		if chance > 0.0 and Rng.chance(chance):   # 【批 34-E】随机数唯一出口 ✓ 联机只改这一处
			dmg *= 1.0 + bonus
			out["is_crit"] = true
	# 【批 34-O】**受伤减免** ✓ 结算最后一步 ✓ 上限 90%（防无敌 ✗）
	var reduction := clampf(_stat_of(victim, StatBlock.StatType.DAMAGE_REDUCTION), 0.0, 0.9)
	if reduction > 0.0:
		dmg *= 1.0 - reduction
		out["reduction"] = reduction
	return dmg

# 读一个单位的某个属性（没有 stats / 没有这个属性都返回 0 ✓ 结算层不必知道谁有谁没有 ✓）
static func _stat_of(unit, stat: int) -> float:
	if unit == null or not is_instance_valid(unit):
		return 0.0
	var st = unit.get("stats")
	if st == null or not (st is StatBlock):
		return 0.0
	return float((st as StatBlock).get_final(stat))

# ---------- 落地（结算 + 打血 + 反伤）—— 所有攻击都走这两个函数 ✓ 别再各自 `take_damage` ✗ ----------

# 走攻防差的一击（普攻 / 用防御的技能 ✓）
static func strike(attacker, victim, attack: float, defense: float, is_skill: bool = false, allow_crit: bool = true) -> Dictionary:
	# 【批 12-B 攻击前钩子】CHARGE 的计数与**一次性修正器**必须在结算之前写好 ✓
	#   否则「第 11 次普攻暴击」会落到第 12 次（off-by-one）✗
	var cr := ConditionRunner.of(attacker)
	if cr != null:
		cr.before_attack(is_skill)
	var res := resolve(attacker, victim, attack, defense, is_skill, allow_crit)
	_apply_to(attacker, victim, res, is_skill)
	if cr != null:
		cr.consume_oneshot()      # 用完即清 ✓（否则后面每次普攻都暴击 ✗）
	return res

# 无视防御的固定伤害一击（技能里 `use_defense = false` 那条 ✓）
static func strike_raw(attacker, victim, amount: float, is_skill: bool = true, allow_crit: bool = false) -> Dictionary:
	var cr := ConditionRunner.of(attacker)
	if cr != null:
		cr.before_attack(is_skill)
	var res := resolve_raw(attacker, victim, amount, is_skill, allow_crit)
	_apply_to(attacker, victim, res, is_skill)
	if cr != null:
		cr.consume_oneshot()
	return res

static func _apply_to(attacker, victim, res: Dictionary, is_skill: bool) -> void:
	if victim == null or not is_instance_valid(victim) or not victim.has_method("take_damage"):
		return
	# 【批 13-A】**闪避**：受击方掷一次 ✓ 闪掉就完全不落地（不扣血 / 不反伤 / 不吸血 ✓）
	#   默认 0 → 永远不闪 → 老行为一字不变 ✓；自检里设 1.0 就是「必定闪」✓ 确定性可断言 ✓
	var dodge := _stat_of(victim, StatBlock.StatType.DODGE)
	if dodge > 0.0 and Rng.chance(dodge):   # 【批 34-E】同上
		res["dodged"] = true
		res["amount"] = 0.0
		return
	# 【批 34-V】**免死** ✓（用户规则：这一击会死 → 不死了 ✓ 免疫这一击 ✓ 然后回血 ✓）
	#   【解耦 · 2026-10-25】of(victim) 可能返回 null（没有条件容器的单位 ✓）—— 先判空再调 ✗ 原来会崩 ✗
	var guard_ratio := 0.0
	var _vg: ConditionRunner = ConditionRunner.of(victim)
	if _vg != null:
		guard_ratio = _vg.try_lethal_guard(float(res["amount"]))
	if guard_ratio > 0.0:
		res["amount"] = 0.0
		res["guarded"] = true
		var st_v = victim.get("stats")
		if st_v != null and st_v is StatBlock and victim.has_method("heal"):
			var mx: float = float((st_v as StatBlock).get_final(StatBlock.StatType.MAX_HP))
			if mx > 0.0:
				victim.heal(mx * guard_ratio, victim)
	# 把 `is_crit` 一路带到飘字 ✓（表现层用它换颜色与大小 ✓ 数值早就定好了 ✓ 不参与结算 ✓）
	victim.take_damage(float(res["amount"]), attacker, bool(res.get("is_crit", false)))
	# 【批 34-T】**受伤事件** ✓ 通知受击方（用户：「受到伤害时…」✓）
	#   ⚠️ 【批 2 修】`of(victim)` 对**没有条件容器的单位**（塔/兵等）返回 **null** ✗ —— 直接点 `notify_event` 会崩 ✗
	var _cr: ConditionRunner = ConditionRunner.of(victim)
	if _cr != null:
		_cr.notify_event(EffectCondition.TriggerType.DAMAGE_TAKEN)
	# 【批 13-A】**吸血**：攻击方按实际落地伤害回血 ✓（默认 0 → 不回血 ✓）
	var ls := _stat_of(attacker, StatBlock.StatType.LIFESTEAL)
	if ls > 0.0 and attacker != null and is_instance_valid(attacker) and attacker.has_method("heal"):
		var leak := float(res["amount"]) * ls
		if leak > 0.0:
			attacker.heal(leak)
	# 反伤：**受击方**身上的 REFLECT ✓ 打回攻击者 ✓ 而且**不再级联**（这一击不带反伤 ✓ 防无限循环 ✓）
	var back: float = reflect_amount(victim, attacker, float(res["amount"]), is_skill)
	if back > 0.0 and attacker != null and is_instance_valid(attacker) and attacker.has_method("take_damage"):
		attacker.take_damage(back, victim)
		res["reflect"] = back

# 反伤（受击方身上的 REFLECT ✓ 打回给攻击者 ✓ **不再触发反伤** ✓ 防无限循环 ✓）
static func reflect_amount(victim, attacker, taken: float, is_skill: bool) -> float:
	var r := 0.0
	for m in modifiers_of(victim, DamageModifier.Scope.VICTIM):
		if m.kind == DamageModifier.Kind.REFLECT and cond_ok(m, attacker, victim, is_skill):
			r += m.value
	return maxf(0.0, taken * r)
