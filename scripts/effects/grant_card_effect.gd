# scripts/effects/grant_card_effect.gd
# 【批 34-F】**随机/指定获得天赋卡** ✓ —— 行为类效果的一员（用户最常用的一类 ✓）
#
# 用户表里的用法（全部由这一个类的字段组合表达 ✓）：
#   `随机获得一本武功秘籍`        → source=LIBRARY, tag_filter="武功秘籍" ✓
#   `额外获得两本武功，且必然是绝世武功` → count=2, name_filter="绝世" ✓
#   `随机获得一张随机非入口的 sp 或 ex`  → rarity_mode=WEIGHTED, sp=85/ex=15, exclude_entry=true ✓
#   `从队友已拥有的天赋里复制一张`      → source=OWNED_TEAM ✓（**单机时自动退化为复制自己 ✓** 用户拍板 ✓）
#   `获得一本未获得的随机武学`          → source=LIBRARY, exclude_owned=true ✓
#
# ⚠️ 联机 ✓：这里**掷骰子**选卡 ✓ → 走 `Rng` ✓ → 将来 Host 定序 / 广播种子 ✓ 只改 rng.gd 一处 ✓
# ⚠️ 获得走 `GameManager.grant_card` ✓ = 唯一核心入口 ✓ 会记录曾拥有 ✓ 并触发解锁重评估 ✓
class_name GrantCardEffect
extends ActionEffect

# 从哪一批卡里挑 ✓
enum Source {
	LIBRARY,     # 天赋库 = 全部卡（含未解锁 ✓ 用户拍板：天赋库=全部卡 ✓）
	OWNED_SELF,  # 自己已拥有的（复制 ✓）
	OWNED_TEAM,  # 队友已拥有的（**单机无队友 → 退化为自己 ✓**）
}

# 稀有度模式 ✓
enum RarityMode {
	ANY,       # 不限稀有度 ✓
	WEIGHTED,  # 先按权重掷一个稀有度 ✓ 再在该稀有度里等概率挑 ✓
}

@export var source: Source = Source.LIBRARY
@export var count: int = 1                       # 获得几张 ✓
@export var tag_filter: String = ""              # 词条过滤（卡片词条含它才可被挑中 ✓ 例：武功秘籍）
@export var name_filter: String = ""             # 名字包含（例：绝世 ✓）
@export var rarity_mode: RarityMode = RarityMode.ANY
@export var sp_weight: float = 0.85             # SP 权重（破碎虚空：85% ✓）
@export var ex_weight: float = 0.15             # EX 权重（15% ✓）
@export var exclude_owned: bool = true          # 排除已拥有 ✓
@export var exclude_entry: bool = true          # 排除入口卡（`非入口` ✓）
@export var talent_cap_bonus: int = 0           # 获得时天赋上限 +N ✓（破碎虚空 ✓）

func execute(ctx: Dictionary) -> Dictionary:
	# 【解耦 · 2026-10-25】按 ctx 解析归属玩家并穿透到各筛选 ✓（原来全程硬连本地玩家 ✗）
	var owner = ActionRunner.player_of(ctx)
	var owner_pid: int = GameManager.LOCAL_PEER_ID if owner == null else int(owner.peer_id)
	var gained: Array = []
	for i in range(maxi(1, count)):
		var card: CardData = _pick_one(owner)
		if card == null:
			break
		if GameManager.grant_card_for(owner_pid, card):
			gained.append(card)
	if gained.is_empty():
		return {"ok": false, "reason": "no_candidate", "got": 0}
	if talent_cap_bonus != 0 and owner != null and owner.talent_slot != null:
		owner.talent_slot.bonus_slots += talent_cap_bonus   # 批 34-M：加到 bonus_slots ✓ 不动 max_slots ✓
	var names: Array = []
	for c in gained:
		names.append(c.card_name)
	print("【获得天赋卡】", names, "（来源 ", source, "）")
	return {"ok": true, "got": gained.size(), "cards": names}

# 挑一张 ✓ 挑不到返回 null ✓（owner = 归属玩家，可能为 null → 内部退回本地玩家 ✓）
func _pick_one(owner) -> CardData:
	var pool: Array = []
	var owner_pid: int = GameManager.LOCAL_PEER_ID if owner == null else int(owner.peer_id)
	match source:
		Source.OWNED_SELF:
			pool = _owned_of(owner_pid)
		Source.OWNED_TEAM:
			pool = _owned_others(owner_pid)
			if pool.is_empty():
				pool = _owned_of(owner_pid)   # 单机退化为自己 ✓ 用户拍板 ✓
		_:
			pool = _library(owner)
	if pool.is_empty():
		return null
	# 稀有度加权（只在 LIBRARY 有意义 ✓）
	if rarity_mode == RarityMode.WEIGHTED and source == Source.LIBRARY:
		var sp: Array = []
		var ex: Array = []
		for c in pool:
			if c.rarity == CardData.Rarity.SP:
				sp.append(c)
			elif c.rarity == CardData.Rarity.EX:
				ex.append(c)
		var total := sp_weight + ex_weight
		if not sp.is_empty() and not ex.is_empty() and total > 0.0:
			var r := Rng.randf() * total
			if r < sp_weight:
				return Rng.pick(sp)
			return Rng.pick(ex)
		if not sp.is_empty():
			return Rng.pick(sp)
		if not ex.is_empty():
			return Rng.pick(ex)
	return Rng.pick(pool)

func _library(owner) -> Array:
	var out: Array = []
	var p = owner if owner != null else GameManager.get_local_player()
	if p == null or p.pool == null:
		return out
	for c in p.pool.all_cards:
		if _passes(c, p):
			out.append(c)
	return out

func _owned_of(peer_id: int) -> Array:
	var out: Array = []
	var p = GameManager.players.get(peer_id)
	if p == null or p.talent_slot == null:
		return out
	for c in p.talent_slot.cards + p.talent_slot.removed_cards:
		if _passes(c, p):
			out.append(c)
	return out

# 队友（**不含自己** ✓）；单机时为空 ✓ → 调用方退化 ✓
func _owned_others(owner_pid: int) -> Array:
	var out: Array = []
	for pid in GameManager.players.keys():
		if int(pid) == owner_pid:
			continue
		for c in _owned_of(int(pid)):
			out.append(c)
	return out

# 过滤：词条 / 名字 / 已拥有 / 入口卡 ✓
#   owner 为可选（【解耦 · 2026-10-25】）：传了按它查已拥有 ✓ 没传退回本地玩家 ✓（兼容直接调用 ✓）
func _passes(c: CardData, owner = null) -> bool:
	if c == null:
		return false
	if tag_filter != "" and not c.tags.has(tag_filter):
		return false
	if name_filter != "" and c.card_name.find(name_filter) < 0:
		return false
	if exclude_entry and c.unlock_rule != null and c.unlock_rule.kind == UnlockRule.Kind.START:
		return false
	if exclude_owned:
		var p = owner if owner != null else GameManager.get_local_player()
		if p != null and p.talent_slot != null and p.talent_slot.ever_owned.has(c.id):
			return false
	return true
