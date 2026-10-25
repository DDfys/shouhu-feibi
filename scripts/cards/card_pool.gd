# scripts/cards/card_pool.gd
class_name CardPool
extends RefCounted

var all_cards: Array[CardData] = []         # 所有卡（从 data/cards/ 扫描）
var unlocked_cards: Array[CardData] = []    # 已解锁、可抽取的卡（待抽卡池）

func _init() -> void:
	load_all_cards()
	unlock_starting_cards()

# 自动扫描 data/cards/ 文件夹，加载所有 .tres
func load_all_cards() -> void:
	var dir = DirAccess.open("res://data/cards/")
	if dir:
		dir.list_dir_begin()
		var file_name = dir.get_next()
		while file_name != "":
			if file_name.ends_with(".tres"):
				var card = load("res://data/cards/" + file_name) as CardData
				if card:
					all_cards.append(card)   # ⚠️ **不过滤** ✗ —— 自检要用它们 ✓ 隐藏放在「开局解锁」那一层 ✓
			file_name = dir.get_next()
		dir.list_dir_end()
	print("卡池加载完毕，共 ", all_cards.size(), " 张卡")

# 【批 6.28 临时 · 用户 2026-10-25 要求】开发期**只保留 2 张起始卡** ✓：老乞丐(card2) + 萧炎(test_xiaoyan)
#   ⚠️ 发布前**删掉这张表** ✗ → 恢复成按 `unlock_rule.kind == START` 判定 ✓
#   ⚠️ 旧逻辑（`unlock_series_count == 0`）**读的是旧字段** ✗ —— 导入的新卡全是 999 ✗ → 开局一张都不进 ✗


# 【批 6.28】**测试卡不进口袋 / 不进池** ✓（用户：把测试卡全部隐藏 ✓）
#   `test_xiaoyan`（萧炎）**不是测试卡** ✓ 是正式卡 ✗ → 白名单保留 ✓
const TEST_CARD_PREFIXES := ["test_card_", "test_cond_", "test_bumie"]

# 【批 6.29】**自检专用** ✓（正式版永远是 false ✓ 行为不变 ✓）
#   为什么 ✗：正式版开局只有入口卡 ✓ → 池里就十几张 ✓ → 但自检需要**指定的测试卡**都在池里 ✓
static var unlock_all_for_tests: bool = false

static func _is_hidden_card(card: CardData) -> bool:
	if card == null:
		return true
	var cid := String(card.id)
	for p in TEST_CARD_PREFIXES:
		if cid.begins_with(p):
			return true
	return false

# 开局解锁的卡 ✓（当前 = DEV_ONLY_START 那 2 张 ✓ 临时 ✓）
func unlock_starting_cards() -> void:
	# 【批 6.29】**正式规则** ✓（用户 2026-10-25 纠正 ✗ 不是开发期白名单 ✓）：
	#   开局只解锁**入口卡** ✓ = `unlock_rule.kind == Kind.START` ✓（文档 §二.2 写死的 ✓）
	#   ⚠️ 旧版读的是 `unlock_series_count == 0` ✗ —— 那是**导入前的旧字段** ✗ 新卡全是 999 ✗ → 一张都不进 ✗
	#   ⚠️ 无 `unlock_rule` 的**老数据** ✓ 仍走旧判据 ✓（零迁移 ✓）
	for card in all_cards:
		# 【批 6.29】自检模式：**全部解锁** ✓（正式版走下面的规则 ✓）
		if unlock_all_for_tests:
			unlocked_cards.append(card)
			continue
		var rule: UnlockRule = card.unlock_rule
		if rule != null:
			if rule.kind == UnlockRule.Kind.START:
				unlocked_cards.append(card)
		elif card.unlock_series_count == 0:
			unlocked_cards.append(card)   # 老数据回退 ✓
	print("开局解锁 ", unlocked_cards.size(), " 张卡")

# 检查是否满足条件，把符合的卡加入已解锁
func check_unlocks(talent_slot: TalentSlot) -> void:
	for card in all_cards:
		if card in unlocked_cards:
			print("跳过：", card.card_name, " 已在已解锁池中")
			continue
		if card.unlock_series == null:
			print("跳过：", card.card_name, " 未设置解锁系列")
			continue
		if card.unlock_series_count <= 0:
			print("跳过：", card.card_name, " 解锁计数为0")
			continue
		var count = talent_slot.get_series_count(card.unlock_series)
		print("检查：", card.card_name, " 当前系列计数 ", count, " / 需要 ", card.unlock_series_count)
		if count >= card.unlock_series_count:
			unlocked_cards.append(card)
			print("【解锁新卡】", card.card_name, " 已加入待抽卡池！")

# ================= 【批 34-F】解锁规则重评估（事件驱动 ✓ 不逐帧 ✗）================
#   用户模型：开局只有入口卡 ✓ → 获得卡后**按各卡自己的解锁条件**逐张进池 ✓（不是一次性全加 ✗）
#   触发点：获得卡 / 击杀 / 波次开始 / 波次结算 / 计数器变化 / 连胜变化 ✓
#   `event` 只用于「何时判定」的规则（RNG_ONCE 只在获得卡时判 ✓）；普通规则每次都评估 ✓
#   返回：本次**新进池**的卡 ✓（UI 可提示「解锁新卡」✓）
func refresh_unlocks(slot: TalentSlot, event: String = "acquire") -> Array[CardData]:
	var added: Array[CardData] = []
	if slot == null:
		return added
	for card in all_cards:
		if card in unlocked_cards:
			continue
		# 老逻辑回退 ✓（没写规则的卡仍然按「系列张数」判 ✓ 零迁移 ✓）
		if card.unlock_rule == null:
			if card.unlock_series != null and card.unlock_series_count > 0 \
				and slot.get_series_count(card.unlock_series) >= card.unlock_series_count:
				unlocked_cards.append(card)
				added.append(card)
			continue
		# 直接给的一类**不进池** ✗（由效果代码发放 ✓）
		if not card.unlock_rule.goes_to_pool():
			continue
		if _rule_satisfied(card, slot, event):
			unlocked_cards.append(card)
			added.append(card)
			print("【解锁新卡】", card.card_name, " 已加入待抽卡池！")
	return added

# 单条规则是否满足 ✓（每类一个分支 ✓ 好审 ✓）
func _rule_satisfied(card: CardData, slot: TalentSlot, event: String) -> bool:
	var rule: UnlockRule = card.unlock_rule
	match rule.kind:
		UnlockRule.Kind.START:
			return true   # 已在池里 ✓ 走不到这里 ✓
		UnlockRule.Kind.AFTER_CARD:
			for id in rule.card_ids:
				if slot.ever_owned.has(id):
					return true
			return false
		UnlockRule.Kind.OWNED_IF_ACQUIRE:
			if rule.card_ids.size() < 2:
				return false
			return slot.ever_owned.has(rule.card_ids[0]) and slot.ever_owned.has(rule.card_ids[1])
		UnlockRule.Kind.COLLECT_SET:
			if rule.card_ids.is_empty():
				return false
			for id in rule.card_ids:
				if not slot.ever_owned.has(id):
					return false
			return true
		UnlockRule.Kind.COUNTER_THRESHOLD:
			return slot.get_counter(rule.counter_name) >= rule.threshold
		UnlockRule.Kind.RNG_ONCE:
			var flag_key := String(card.id) + ":" + str(rule.kind)
			if slot.has_rule_flag(flag_key):
				return false
			if event != "acquire":
				return false   # 只在获得卡时判 ✓
			for id in rule.card_ids:
				if slot.ever_owned.has(id):
					slot.mark_rule_flag(flag_key)   # 判过就不再判 ✓（用户：「仅第一次获得后判定」✓）
					return Rng.chance(rule.chance)
			return false
		UnlockRule.Kind.WIN_STREAK:
			var has_pre: bool = rule.card_ids.is_empty()
			for id in rule.card_ids:
				if slot.ever_owned.has(id):
					has_pre = true
			return has_pre and slot.get_counter("连胜") >= rule.threshold
	return false

# 【批 34-F · 用户拍板】**可抽取** = 已解锁 − 曾经拥有 ✓
#   抽到过就**永久消失** ✓（用户规则：每张天赋只能抽一次 ✓）
#   效果给的卡（复制 / 随机给 / 替换 ✓）**不经过这个池子** ✓ 只记 ever_owned ✓
#   列表里**直接不显示**已拥有的卡 ✓（用户拍板：不是置灰 ✗）
func available_cards(slot: TalentSlot) -> Array[CardData]:
	var out: Array[CardData] = []
	var owned: Dictionary = {} if slot == null else slot.ever_owned
	for c in unlocked_cards:
		if not owned.has(c.id):
			out.append(c)
	return out

# 池子里还有没有可抽的 ✓（GameManager 判「能不能抽」用它 ✓ 不要直接看 unlocked_cards ✗）
func has_available(slot: TalentSlot) -> bool:
	return not available_cards(slot).is_empty()

# 抽取5张（只从**可抽取**里抽 ✓ slot 为空时退化为「全部已解锁」✓ 兼容老调用）
# 【批 34-M】**幸运**影响 SP/EX 出现率 ✓（用户：略微影响 ✓ 系数我定 = **每点 +2%** ✓）
#   luck=0 → 全权重 1.0 → **与原来均匀抽取完全一致** ✓（零迁移 ✓）
func draw_five(slot: TalentSlot = null, luck: float = 0.0) -> Array[CardData]:
	var pool := available_cards(slot)
	var result: Array[CardData] = []
	var luck_bonus := maxf(0.0, luck) * 0.02   # 每点幸运 +2% 权重 ✓（10 点 = +20% ✓「略微」✓）
	var count: int = mini(5, pool.size())
	for i in range(count):
		# 权重抽样 ✓（带幸运时 SP/EX 权重更高 ✓）
		var weights: Array = []
		var total := 0.0
		for c in pool:
			var w := 1.0
			if luck_bonus > 0.0 and (c.rarity == CardData.Rarity.SP or c.rarity == CardData.Rarity.EX):
				w = 1.0 + luck_bonus
			weights.append(w)
			total += w
		var r := Rng.randf() * total
		var idx := 0
		var acc := 0.0
		for j in range(pool.size()):
			acc += float(weights[j])
			if r <= acc:
				idx = j
				break
		result.append(pool[idx])
		pool.remove_at(idx)
	return result
