# scripts/cards/talent_slot.gd
class_name TalentSlot
extends RefCounted

var cards: Array[CardData] = []       # 玩家已拥有的天赋卡
var removed_cards: Array[CardData] = []  # 被移除的卡（保留效果和计数，但不占格）
# 【批 34-F · 用户拍板】**曾经拥有**的卡 ID ✓（一旦得到就永久记录 ✓）
#   规则：每张天赋**只能抽一次** ✓ 抽到后从天赋池**永久消失** ✓（不能再抽到第二张 ✗）
#   但**效果给的**（复制 / 随机给 / 替换 ✓）**不经过天赋池** ✓ 可以直接得到重复的卡 ✓
#   为什么不能用「当前拥有」判断：**进化**会把旧卡从 cards / removed_cards 里彻底删掉 ✗
#   → 只有 ever_owned 能保证「进化掉的旧卡不回池」✓（否则旧卡会重新可抽 ✗）
var ever_owned: Dictionary = {}      # card.id -> true ✓
# 【批 34-F】**自定义计数器** ✓（旧部 / 荣光 / 武道造诣 / 连胜 … ✓ 全部**每玩家** ✓ 联机不用同步 ✓）
var counters: Dictionary = {}        # 名字 -> int ✓
# 【批 34-F】规则的一次性判定标记 ✓（RNG_ONCE 用完就置 ✓）
#   注意：**不能把标记存在 UnlockRule 资源上** ✗ —— 资源是共享的 ✗ 联机时会串号 ✗
var rule_flags: Dictionary = {}      # "<card_id>:<kind>" -> true ✓
# 【批 34-I】武学卡的**修炼值**（每张卡独立 ✓ 用户表备注：每次击杀+1、波次结算+10 ✓ 每 100 = 1 层 ✓）
#   增长时**额外**加「修炼速度」属性 ✓（固定值 ✓ 用户拍板语义 ✓）
var card_counters: Dictionary = {}   # card_id -> 修炼值 ✓
# 【批 6.34】**卡的一次性动作台账 → 玩家级** ✓（用户 2026-10-25 实测：同一张卡被 HeroA/HeroB **各触发一次** ✗）
#   旧位置在 `HeroProgress`（**每个英雄一份** ✗）→ 两个英雄各给一次 ✗ → 卡是玩家的 ✓ 台账也必须在玩家身上 ✓
var fired_card_actions: Dictionary = {}   # card_id -> true ✓
const TRAINING_PER_LAYER := 100      # 每 100 修炼值 = 1 层 ✓（用户表备注 ✓）
var max_slots: int = 40               # 开局最大天赋格
# 【批 34-M】**天赋上限加成** ✓（英雄重算时从这里同步 ✓ 用户：卡槽上限=天赋上限 ✓ 同一个概念 ✓）
var bonus_slots: int = 0              # 来自属性 TALENT_CAP ✓ + 获得卡时的永久 +N ✓

# 实际容量 = 基础 + 加成 ✓（凡是判断/显示容量都该用它 ✓ 不要直接用 max_slots ✗）
func get_capacity() -> int:
	return max_slots + bonus_slots
var used_slots: int = 0               # 当前已占用的天赋格

# 添加天赋卡到天赋格
func add_card(card: CardData) -> bool:
	var cost = 1 if card.is_occupying else 0
	
	# 检查天赋格是否足够
	if used_slots + cost > get_capacity():
		print("【天赋格已满】无法放入：", card.card_name)
		return false
		
	# 放入天赋格
	cards.append(card)
	used_slots += cost
	
	# 【批 34-F】记录「曾拥有」✓ —— 抽卡池据此排除 ✓（效果给 / 复制 / 替换也走这里 ✓ 同样记录 ✓）
	ever_owned[card.id] = true
	
	# 发送信号，通知UI刷新
	EventBus.talent_slot_updated.emit(cards)
	
	print("【放入天赋格】", card.card_name, " | 当前占用：", used_slots, "/", get_capacity(), " 格")
	return true

# 移除天赋卡（从面板消失，但保留效果与计数）
func remove_card(card: CardData) -> void:
	var index = cards.find(card)
	if index != -1:
		var cost = 1 if card.is_occupying else 0
		used_slots -= cost
		cards.remove_at(index)
		
		# 关键：不销毁，而是放入“收容所”
		removed_cards.append(card)
		
		EventBus.talent_slot_updated.emit(cards)
		print("【移除天赋】", card.card_name, " 已隐藏，效果保留。当前占用：", used_slots, "/", get_capacity(), " 格")

# 【批 34-F】计数器读写 ✓
func get_counter(name: String) -> int:
	return int(counters.get(name, 0))

func add_counter(name: String, amount: int = 1) -> void:
	if name == "":
		return
	counters[name] = get_counter(name) + amount

# 【批 34-I】修炼值读写 ✓（每张卡独立 ✓）
func get_card_counter(card_id: String) -> int:
	return int(card_counters.get(card_id, 0))

func add_card_counter(card_id: String, amount: int) -> void:
	if card_id == "" or amount == 0:
		return
	card_counters[card_id] = get_card_counter(card_id) + amount

# 层数 = 修炼值 / 100（整数 ✓ 向下取整 ✓）
func get_card_layers(card_id: String) -> int:
	return get_card_counter(card_id) / TRAINING_PER_LAYER

# 【批 34-F】规则一次性标记 ✓
func has_rule_flag(key: String) -> bool:
	return rule_flags.has(key)

func mark_rule_flag(key: String) -> void:
	rule_flags[key] = true

# 获取当前天赋格状态（用于UI显示）
func get_talent_status() -> String:
	return str(used_slots) + " / " + str(get_capacity()) + " 天赋格"

# 统计某个系列在天赋格和收容所里一共有多少张卡
func get_series_count(target_series: SeriesData) -> int:
	var count = 0
	for card in cards:
		if card.series == target_series:
			count += 1
	for card in removed_cards:
		if card.series == target_series:
			count += 1
	return count

# 进化：将卡槽中的旧卡替换为新卡
func evolve_card(old_card_id: String, new_card: CardData) -> bool:
	for i in range(cards.size()):
		if cards[i].id == old_card_id:
			# 找到旧卡，进行替换
			cards[i] = new_card
			# 因为每张卡只占1格，所以格子数量不变，不需要改变 used_slots
			# 【批 34-F】新卡也记「曾拥有」✓（旧卡早已在 ✓ 进化后**不回池** ✓）
			ever_owned[new_card.id] = true
			
			EventBus.talent_slot_updated.emit(cards)
			print("【进化成功】", old_card_id, " 进化为 ", new_card.card_name)
			return true
			
	print("【进化失败】未找到卡牌：", old_card_id)
	return false
