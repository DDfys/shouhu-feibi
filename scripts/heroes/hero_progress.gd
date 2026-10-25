# scripts/heroes/hero_progress.gd
# 英雄进度 = 英雄的「灵魂」：等级、经验、技能点、成长台账、状态。
# 英雄节点只是「身体」。身体可换，灵魂不灭——替换英雄时保留本对象，让新节点继承引用。
class_name HeroProgress
extends RefCounted

# 英雄状态机（见 DESIGN「五、英雄状态机与失败条件」）
enum HeroState {
	ALIVE,     # 存活
	REVIVING,  # 已确认有复活途径，倒计时中
	WAITING    # 暂时无复活途径，等待救援（非终态）
}

var hero_data: HeroData = null     # 英雄白板模板
var current_level: int = 1
var current_exp: int = 0           # **整数** —— 经验天然是整数，整数比较精确，永远没有浮点边界问题
var skill_points: int = 0
# 成长台账。每条 = {instance_uid, source_card_id, stat_type, value_type, growth_value, retroactive_level}
#
# 【两个 uid 语义不同，不要混用】
#   - 桶 key `source_uid`（StatBlock.add_percent 用）= **效果来源**标识，取 card.id。
#     同名卡落同一个桶 → 百分比**相加**；不同卡不同桶 → **相乘**。
#   - 台账组 key `instance_uid`（本文件用）= **一次登记的卡实例**标识，形如 `hp3_g_pct#1`。
#     卡实例级唯一，用于整组增删；同名卡的每个实例各占一组。
#     分开命名就是为了防止有人把「同名卡相加」误改成「同名卡相乘」。
var bonus_growths: Array = []
var owner_peer_id: int = 0
var can_revive_others: bool = false  # 是否带复活技能/道具（第十二步只预留入口）
var state: HeroState = HeroState.ALIVE
# 【已删】（第十六刀收尾批）这里原来有个 `var body: Node` —— 全项目**只有写、没有读** ✓（死钩子 ✓）。
#   按本项目「不提前抽象」（unit_stats.gd 里写着同一条 ✓）删掉 ✓；将来真做「换身体 / 回基地复活」时再加 ✓，
#   那时它会和「复活点 / 落点规则」一起设计 ✓ 而不是现在先留一个没人读的字段 ✗
# 卡的一次性动作**已触发台账**（第十五刀 15.4）：card_id → true。
# 【为什么在灵魂上】动作是「这个英雄对这张卡只做一次」——变身换形态、节点重建都不该二次触发；
#   反过来，进收容所（移除的卡）与进化都不回滚已经发生的动作 ✓
# 【批 6.34】**台账已移到玩家层**（`TalentSlot.fired_card_actions` ✓ 因为卡是玩家的一份 ✓）。
#   这里保留成一个**只读转发属性** ✓ —— 旧调用方（自检 Z62~Z65）**一行都不用改** ✓。
#   ⚠️ 为什么当初放这里 ✗：以为「灵魂侧 = 每英雄一份」✓ 但用户实测 HeroA/HeroB **各触发一次** ✗。
var fired_card_actions: Dictionary:
	get:
		var p = GameManager.players.get(int(owner_peer_id))
		if p == null or p.talent_slot == null:
			return {}
		return p.talent_slot.fired_card_actions

var _uid_seq: int = 0              # 台账「登记组」的编号，同名卡也能精确区分

# 实例标识：台账 instance_uid 的作用域前缀，形如 "hp3_g_pct#1"。
# 带上它就不必依赖「桶按英雄独立」这个隐含假设，前缀本身也是文档。
static var _next_instance_id: int = 0
var instance_id: int = 0
var uid_prefix: String = ""

func _init() -> void:
	_next_instance_id += 1
	instance_id = _next_instance_id
	uid_prefix = "hp%d" % instance_id

# ---------- 等级与经验 ----------

# 升到下一级还需要多少经验（曲线数值外置在 HeroData）。**整数**，向上取整。
# 满级返回 **0** —— 约定为「**没有下一级**」的哨兵值。
# ⚠️ 所以任何拿它当分母的地方（升级进度条）必须先判 0，满级要显示「满级」而不是 x/0。
func exp_to_next() -> int:
	if hero_data == null or current_level >= hero_data.max_level:
		return 0
	return int(ceil(hero_data.xp_base * pow(float(current_level), hero_data.xp_growth)))

# 加经验。用 while 循环，一次加太多也能连升多级；满级后不再累加。返回本次升了几级。
#
# 【本函数**不触发重算**】升级不会在这里改属性。
#   需要重算请走 Hero.add_exp() —— 它会 recalculate_stats() 并广播 hero_leveled_up /
#   hero_exp_changed。**第六刀起所有经验注入都必须走 Hero.add_exp()。**
func add_exp(amount: int) -> int:
	if hero_data == null or current_level >= hero_data.max_level:
		return 0
	current_exp += amount
	var gained := 0
	while current_level < hero_data.max_level:
		var need := exp_to_next()
		# need <= 0 是兜底：满级时 exp_to_next() 返回 0（哨兵），正常走不到这里；
		# 万一将来曲线配错（xp_base = 0）也不会死循环。
		if need <= 0 or current_exp < need:
			break
		current_exp -= need
		current_level += 1
		skill_points += 1   # 每升一级给 1 点技能点
		gained += 1
	if current_level >= hero_data.max_level:
		current_exp = 0   # 满级后经验不再累加
	return gained

# ---------- 成长台账 ----------

# active_cards = 天赋格的 cards + 收容所的 removed_cards（移除的卡保留效果）。
# 只增不重写：第一次见到某张卡时登记一组记录，并盖上「获得时的等级」戳，之后永不改写；
# 只有当卡从两个列表里都消失（只可能是进化）才把那一组删掉。
#
# 计数口径是「**登记组**」而不是「记录条数」：一次登记 = 一个 source_uid = 一组记录。
# 这样「一张卡多条成长效果」「伪属性展开成三条」都不会让判据失真（否则会重复登记 / 多删）。
func sync_growth_ledger(active_cards: Array, level_now: int, unit_context: Dictionary) -> void:
	var recorded := _count_groups()
	var used := {}
	for card in active_cards:
		if card == null:
			continue
		var cid: String = card.id
		var idx := int(used.get(cid, 0))
		used[cid] = idx + 1
		if idx >= int(recorded.get(cid, 0)):
			_record_card_growths(card, level_now, unit_context)

	var active := _count_by_id(active_cards)
	for cid in recorded.keys():
		var extra := int(recorded[cid]) - int(active.get(cid, 0))
		if extra > 0:
			_remove_growth_groups(cid, extra)

func _count_by_id(cards: Array) -> Dictionary:
	var out := {}
	for card in cards:
		if card != null:
			out[card.id] = int(out.get(card.id, 0)) + 1
	return out

# 按「登记组」计数：{card_id: 该卡的登记组数}（同一个 instance_uid 只算一次）
func _count_groups() -> Dictionary:
	var seen := {}
	var out := {}
	for rec in bonus_growths:
		var uid: String = rec.instance_uid
		if seen.has(uid):
			continue
		seen[uid] = true
		var cid: String = rec.source_card_id
		out[cid] = int(out.get(cid, 0)) + 1
	return out

# 写台账前先过 StatBlock.targets（只读谓词，复用 _matches 的同一套过滤规则）；
# 整张卡一条都不命中就一条都不写。
# 写入前把伪属性展开成真实属性 —— 台账是存储，存储里只能有真实属性。
func _record_card_growths(card, level_now: int, unit_context: Dictionary) -> void:
	var entries: Array = []
	for e in card.effects:
		if not (e is GrowthEffect):
			continue
		if not StatBlock.targets(e, unit_context):
			continue
		for st in StatBlock.expand_stat(e.growth_stat_type, unit_context):
			entries.append({
				"stat_type": st,
				"value_type": e.value_type,
				"growth_value": e.growth_value,
				# 补齐 = 从 1 级算起；不补齐 = 从获得时那一级算起
				"retroactive_level": 1 if e.growth_retroactive else level_now,
			})
	if entries.is_empty():
		return

	# 一次登记 = 一个 instance_uid = 一组记录（前缀带英雄作用域，形如 hp3_g_pct#1）
	_uid_seq += 1
	var group_uid := "%s_%s#%d" % [uid_prefix, card.id, _uid_seq]
	for entry in entries:
		bonus_growths.append({
			"instance_uid": group_uid,
			"source_card_id": card.id,
			"stat_type": entry.stat_type,
			"value_type": entry.value_type,
			"growth_value": entry.growth_value,
			"retroactive_level": entry.retroactive_level,
		})

# 整组删除：删掉该 card_id 的最后 count 个「登记组」（不是 count 条记录）
func _remove_growth_groups(card_id: String, count: int) -> void:
	if count <= 0:
		return
	var groups: Array = []
	for rec in bonus_growths:
		if rec.source_card_id == card_id and not groups.has(rec.instance_uid):
			groups.append(rec.instance_uid)
	if groups.is_empty():
		return
	var drop := {}
	for i in range(maxi(0, groups.size() - count), groups.size()):
		drop[groups[i]] = true
	var kept: Array = []
	for rec in bonus_growths:
		if rec.source_card_id == card_id and drop.has(rec.instance_uid):
			continue
		kept.append(rec)
	bonus_growths = kept

# 固定值成长：Σ (当前等级 - retroactive_level) × 成长值；等级不大于 retroactive_level 时该项为 0
func growth_bonus_for(stat_type: int) -> float:
	var total := 0.0
	for rec in bonus_growths:
		if rec.stat_type != stat_type:
			continue
		if int(rec.get("value_type", CardEffect.ValueType.FLAT)) != CardEffect.ValueType.FLAT:
			continue
		var span := current_level - int(rec.retroactive_level)
		if span > 0:
			total += float(span) * float(rec.growth_value)
	return total

# 百分比成长：按来源卡分组返回**原始点数** { source_card_id: { stat_type: 点数 } }。
# 除以 100 由 StatBlock 出口统一做，台账只存原始点数。
func growth_percent_points_by_source() -> Dictionary:
	var out := {}
	for rec in bonus_growths:
		if int(rec.get("value_type", CardEffect.ValueType.FLAT)) == CardEffect.ValueType.FLAT:
			continue
		var span := current_level - int(rec.retroactive_level)
		if span <= 0:
			continue
		var cid: String = rec.source_card_id
		var per: Dictionary = out.get(cid, {})
		var st: int = rec.stat_type
		per[st] = float(per.get(st, 0.0)) + float(span) * float(rec.growth_value)
		out[cid] = per
	return out