# scripts/stats/unit_stats.gd
# 「**无 HeroProgress 的属性消费者**」：塔（第九刀）/ 兵（下一刀）共用。
#
# 【为什么和 Hero 分叉，将来会不会合流】—— 后来人先读这段，别以为 Hero 也该改用本类：
#   Hero.recalculate_stats() 的白板 = HeroData 白板 **+ 等级成长 + 成长台账追溯**；
#   等级 / 经验 / 技能点 / 台账全挂在 HeroProgress（「灵魂」）上 —— 那是英雄独有的三段输入。
#   塔 / 兵既没有等级也没有台账，白板就是 UnitData 的原值。
#   两者真正的**交集**只有「读玩家天赋格的卡 → 遍历 cards ∪ removed_cards → StatBlock.apply」，
#   而那一段已经抽成 StatBlock.apply_all()（英雄也调它），所以**没有第二份循环**。
#   【将来合流的条件】兵如果也要等级：先看它用不用 HeroProgress ——
#     用 → 让兵走 Hero 那条（或把 HeroProgress 泛化成「单位进度」）；
#     不用 → 给本类加一个「等级成长」入参。
#   **不要现在提前抽象** —— 那是 YAGNI，不是复用。
class_name UnitStats
extends RefCounted

var stats: StatBlock = StatBlock.new()   # 最终值都从这里读（get_final / get_base）
var unit_data: UnitData = null
var owner_peer_id: int = 0               # 谁的单位 —— 决定吃谁的天赋格（也是 SELF 作用域的来源）

func setup(p_unit_data: UnitData, p_owner_peer_id: int) -> void:
	unit_data = p_unit_data
	owner_peer_id = p_owner_peer_id

# 重算：白板 → 出厂被动 → 天赋卡 → **运行时容器** → StatBlock.recalculate。
# 调用时机：单位 _ready() 一次；每次 EventBus.talent_slot_updated（抽卡 / 移除 / 进化）一次；
#   以及**条件效果新触发**时（第十二刀 —— 条件写进 active_effects 之后要重算一次）。
# 【两个入参都由**节点**提供】容器是"身体状态"、存活秒数是"这局活了多久"，都归节点；
#   本类不主动去问节点（它没有节点引用），只负责算。
func recalculate(active_effects: Dictionary = {}, alive_time: float = 0.0) -> void:
	if unit_data == null:
		return
	stats.clear_modifiers()
	# 【解耦 · 2026-10-25 蓝图A】白板字典走唯一构造点 ✓（原来本文件手写一份 ✗ 加属性三处同步 ✗）
	var base := StatBlock.base_stats_from(unit_data)
	var ctx := make_context(base, alive_time)

	# 唯一循环：把「这个单位身上有哪些来源」逐条进池（顺序 = 应用顺序）。
	for s in collect_sources(active_effects):
		StatBlock.apply_all(stats, s["effects"], s["uid"], ctx)

	# 出口。**primary_attr 传 NO_PRIMARY_ATTR** —— 兵 / 塔没有力敏智（DESIGN §二.2 末条），
	# 而且 base_stats 里根本没有 STR/AGI/INT 三个键，所以换算项恒为 0
	# （第六刀那个「非法主属性静默跳过」的坑在这条路径上不存在）。
	stats.recalculate(base, StatBlock.NO_PRIMARY_ATTR)

# 「这个单位身上有哪些效果来源」的**统一视图**：重算与自检 / 调试共用这一份，不写两遍。
# 返回 [{uid, effects}]，顺序 = 应用顺序（出厂被动 → 天赋卡 → 运行时容器）。
# ⚠️ **不能展平成一个 Array[CardEffect]**：source_uid 决定百分比桶「同 uid 相加、不同 uid 相乘」，
#   丢掉 uid 会让两张不同来源的 +50% 变成相加（语义悄悄退化）。
func collect_sources(active_effects: Dictionary = {}) -> Array:
	var out: Array = []
	# ① 出厂自带被动（uid = "<id>.passive"，与 hero.gd 同口径：同 uid 相加）
	out.append({"uid": unit_data.id + ".passive", "effects": unit_data.passive_effects})
	# ② 天赋卡：cards ∪ removed_cards（**移除 = 收起，效果仍在**，DESIGN §二.4）
	#    target_type 过滤在 StatBlock._matches 里：TOWER 卡只作用到塔、HERO 卡作用不到塔。
	for card in active_cards():
		if card != null:
			out.append({"uid": card.id, "effects": card.effects})
	# ③ 运行时容器（条件效果触发后写进来的那部分；key 就是来源 uid）
	for uid in active_effects.keys():
		out.append({"uid": String(uid), "effects": active_effects[uid]})
	return out

# 白板：**唯一构造点在 StatBlock.base_stats_from** ✓（【解耦 · 2026-10-25 蓝图A】原手写字典已删 ✓）
# 兵 / 塔不含力敏智 ✓ 塔不移动 → MOVE_SPEED 恒为 0（同一套规则 ✓）。

# unit_context：**纯数据快照**（不是节点引用），统一走 StatBlock.make_context。
# unit_type 决定 _matches 的 target_type 过滤（TOWER / SOLDIER / ALL_UNITS 才吃得掉）。
# source_peer_id = owner_peer_id：SELF 作用域的卡按「单位归属玩家」过滤。
func make_context(base: Dictionary, alive_time: float = 0.0) -> Dictionary:
	return StatBlock.make_context(base, StatBlock.NO_PRIMARY_ATTR, unit_data.unit_type,
		unit_data.id, owner_peer_id, owner_peer_id, alive_time)

# 玩家天赋格的 cards + 收容所的 removed_cards（移除 = 收起，仍生效；进化才会让旧卡彻底消失）。
func active_cards() -> Array:
	var p: PlayerData = GameManager.players.get(owner_peer_id)
	if p == null or p.talent_slot == null:
		return []
	var out: Array = []
	out.append_array(p.talent_slot.cards)
	out.append_array(p.talent_slot.removed_cards)
	return out
