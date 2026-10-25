# scripts/core/game_manager.gd
extends Node

const LOCAL_PEER_ID := 0

# 击杀经验的分享半径：怪死时，**以死亡位置为圆心、这个半径内的所有英雄各自获得全额**（不平分）。
# 半径内没有英雄 → 经验丢弃；基地不是英雄，不参与。
# 【为什么就放这里】（第十六刀收尾批**复核过**的结论 ✓ 不是忘了拆 ✗）
#   本条原标「【临时放这】」✓ 收尾批重新判了一次：现在**只有这一个**战斗规则常量 ✓ ——
#   为一个常量新开 `battle_rules.gd` 是**提前抽象** ✗（项目自己的规矩：见 unit_stats.gd 顶部「不要现在提前抽象」✓）。
#   判据（照抄原来那句的触发条件 ✓）：**当第二个这类常量出现时**（伤害减免 / 索敌 / 复活时长…）→
#   参照 scripts/core/economy.gd 抽成独立文件 ✓；在那之前它就在这里，且**不许再多堆** ✗。
const EXP_SHARE_RADIUS := 1200.0

# 当前对局的玩家数据：peer_id -> PlayerData（单机时只有一个本地玩家）
var players: Dictionary = {}

# 英雄状态机与救援窗口（全队共用一份）
var hero_states: HeroStateTracker

# 波次系统（RefCounted，没有 _process —— 由本节点每帧 tick 驱动）
var wave_manager: WaveManager

# 建造系统（RefCounted，与 WaveManager 同构：没有 _process，也**不直接碰场景**——生成交给 BuildSite）
var build_manager: BuildManager

# 编队（第十一刀）：键 = 1..9，值 = 存编队那一刻的选中集合快照。
# 【为什么放这里】它是**玩家级的全局数据**，与 players 同级。不放 SelectionController ——
#   那是场景节点，场景重载即丢；也不新增 Autoload（硬约束：只有 EventBus / GameManager / NetworkBridge）。
# 只对 selectable 组的成员有效（框选规则不变）；调出时会过滤掉已死亡 / 已释放的节点。
var formations: Dictionary = {}

func _ready() -> void:
	hero_states = HeroStateTracker.new()
	hero_states.name = "HeroStateTracker"
	add_child(hero_states)
	players[LOCAL_PEER_ID] = create_player(LOCAL_PEER_ID)

	# RefCounted 没有 name 属性，不要给它取名。
	wave_manager = WaveManager.new()
	build_manager = BuildManager.new()   # 同上：RefCounted，不要取名
	# 怪物死亡：金币 + 经验都在这里结算。
	#   金币：仍然**无条件**给本地玩家（第四刀的语义，等多人归属那一刀统一）。
	#   经验：按**死亡位置半径**分发给范围内所有英雄 —— 不走击杀归属，怪自己也不碰 GameManager。
	EventBus.enemy_died.connect(_on_enemy_died)
	# 【批 34-F】解锁重评估的**事件接线** ✓（用户模型：事件 → 全表重评估 → 满足就进池 ✓）
	#   注意：**逐帧不判** ✗ —— 只有这些事件发生时才评估 ✓ 61 张卡 × 若干净字典查找 ≈ 5µs ✓ 可忽略
	EventBus.wave_started.connect(_on_wave_started_unlocks)
	EventBus.wave_cleared.connect(_on_wave_cleared_unlocks)

# 波次系统是 RefCounted，没有 _process —— 由这里每帧推它（见 WaveManager.tick）
func _process(delta: float) -> void:
	if wave_manager != null:
		wave_manager.tick(delta)
	# 【批 1】**回合失败检查** ✓ 每 **1 秒**一次 ✓
	#   ⚠️ 1 秒不是性能优化 ✗ —— 一次组扫描是微秒级 ✓ 选 1 秒是为了**容错** ✓
	#   （死亡节点当帧还在树里 ✓ 未来有 60 秒重生英雄时也需要窗口 ✓ 用户拍板 ✓）
	_round_check_acc += delta
	if _round_check_acc >= ROUND_CHECK_INTERVAL:
		_round_check_acc = 0.0
		_check_round_failure()

# ---------- 【批 1】玩家生命值 / 回合失败 / 游戏结束 ----------
#   用户 2026-10-24 定义 ✓：
#     · 玩家生命值初始 100 ✓ 无上限 ✓ 不自然回复 ✓ 归零 = 游戏失败 ✓
#     · 回合失败 = **我方战斗单位（兵+塔+英雄）全部消失** ✓ **不含无敌基地** ✗
#     · 「能复活就不算失败」✓（单位实现 can_revive() ✓ 未来 60 秒重生英雄用它 ✓）
#     · 扣血 ✓ 普通回合 = **只扣自己**（敌人存活×1 + 波数 ✓）；**Boss 回合 = 全体各扣波数** ✓
const ROUND_CHECK_INTERVAL := 1.0
var _round_check_acc: float = 0.0
var _game_over_fired: bool = false

# 我方战斗单位统计 ✓ 返回 {living, revivable} ✓
#   ⚠️ **无敌单位不计入** ✓（基地是无敌出兵点 ✓ 不吸引仇恨/不参与失败 ✓）
#   ⚠️ **已进删除队列的不计** ✓（死亡当帧还在树里 ✗ 会误判 ✓）
func roster_state() -> Dictionary:
	var living := 0
	var revivable := 0
	for g in ["unit", "building", "heroes"]:
		for n in get_tree().get_nodes_in_group(g):
			if n == null or not is_instance_valid(n) or n.is_queued_for_deletion():
				continue
			# ⚠️ 不能 `bool(n.get(...))` ✗ —— 没该属性的节点返回 null ✓ `bool(null)` 报错 ✗
			var inv_n = n.get("invincible")
			if inv_n != null and bool(inv_n):
				continue
			# 【批 1】**英雄要按状态算** ✗ —— WAITING 是**已死** ✓ 不能算活着 ✗
			#   （否则关了自动复活也永远判不出「我方全灭」✗ —— 这是用户实测反馈的坑 ✓）
			var state_ok := true
			if n.has_method("hero_progress") or n.get("hero_progress") != null:
				var hp_prog = n.get("hero_progress")
				if hp_prog != null:
					state_ok = int(hp_prog.state) == int(HeroProgress.HeroState.ALIVE)
			if not state_ok:
				continue
			living += 1
			if n.has_method("can_revive") and bool(n.can_revive()):
				revivable += 1
	return {"living": living, "revivable": revivable}

func _check_round_failure() -> void:
	if wave_manager == null or _game_over_fired:
		return
	if wave_manager.in_prep or wave_manager.finished or wave_manager.round_failed_this_round:
		return
	var st := roster_state()
	if int(st["living"]) == 0 and int(st["revivable"]) == 0:
		apply_round_failure("all_dead")

# 回合失败 ✓（扣血 + 交给 WaveManager 进下一轮备战 ✓）
#   ⚠️ 批 1 **不清场、不复原** ✗（那是批 4 ✓）
func apply_round_failure(cause: String) -> void:
	if wave_manager == null:
		return
	var wave: int = wave_manager.wave_index
	var enemy_alive: int = wave_manager.alive_enemy_count()
	var boss_round: bool = WaveManager.is_boss_wave(wave)
	if boss_round:
		# Boss 回合失败 → **所有玩家各扣「波数」** ✓（用户 ✓）
		for pid in players.keys():
			damage_player(int(pid), wave)
	else:
		# 普通回合失败 → **只扣自己** ✓（单机 = 本地玩家；多人归属细化留批 3 ✓）
		damage_player(LOCAL_PEER_ID, enemy_alive + wave)
	print("【回合失败】第 ", wave, " 波 cause=", cause, " 敌人存活=", enemy_alive, " boss回合=", boss_round)
	on_round_end("round_failed")   # 【批 4】清场 + 复原 ✓
	EventBus.round_failed.emit(wave, cause)
	wave_manager.on_round_failed()
	_check_game_over()

# 【解耦 · 2026-10-25 蓝图B 前置】升公开 ✓ —— 玩家扣血的合法操作点（自检直用 ✓ 联机伤害入口 ✓）
func damage_player(peer_id: int, amount: int) -> void:
	var p: PlayerData = players.get(peer_id)
	if p == null:
		return
	p.player_hp = maxi(0, p.player_hp - maxi(0, amount))
	EventBus.player_hp_changed.emit(peer_id, p.player_hp)
	print("【玩家扣血】玩家 ", peer_id, " -", amount, " → ", p.player_hp)

# 【批 4 · 2026-10-24 用户】**回合结束** ✓（「回合结束时清空场地 ✓ 刷新我方单位 ✓」）
#   触发 ✓：回合胜利（波次清空 ✓）或回合失败 ✓ —— 两者都走这里 ✓
#   ⚠️ 兵/塔的**原地复活还没做** ✗ —— 它们在死亡时 `queue_free` ✗ 需要「死亡记录」才能重建 ✓（下一轮 ✓）
# ---------- 【批 4.5】兵 / 塔的**死亡记录**与**回合结束原地复原** ----------
#   用户：「死亡的单位 / 被摧毁的建筑**全部原地复活**」✓
#   为什么必须记录 ✗：兵和塔死亡时**直接 queue_free** ✓ 节点没了 ✗ 不可能「就地站起来」✗
#   → 死亡时记下「白板 + 位置 + 归属 + 父节点」✓ 回合结束时**按记录重建** ✓
#   ⚠️ 联机 ✓：记录里带 `peer_id` ✓ 每玩家各自的单位 ✓ 不用同步 ✓
const UNIT_SCENES := {
	"soldier": "res://scenes/units/soldier.tscn",
	"tower": "res://scenes/units/tower.tscn",
}
var round_graveyard: Array[Dictionary] = []   # 本回合死亡的我方单位 ✓

# 死亡时调用 ✓（`Soldier.die()` / `Tower.die()` 在 queue_free 之前调 ✓）
func record_dead_unit(kind: String, data: Resource, pos: Vector2, peer_id: int, parent: Node) -> void:
	if data == null:
		return
	round_graveyard.append({
		"kind": kind,
		"data": data,
		"pos": pos,
		"peer": peer_id,
		"parent": parent,
	})

# 回合结束 → 逐个**原地重建** ✓（父节点还在就挂回去 ✓ 不在就挂到场景根 ✓）
func revive_graveyard() -> void:
	var n := 0
	for rec in round_graveyard:
		var kind := String(rec.get("kind", ""))
		if not UNIT_SCENES.has(kind):
			continue
		var scene := load(String(UNIT_SCENES[kind])) as PackedScene
		if scene == null:
			continue
		var u = scene.instantiate()
		# 白板 / 归属 / 位置 ✓ 必须在 add_child 之前设 ✓（_ready 里要用）
		if kind == "soldier":
			u.soldier_data = rec["data"]
		elif kind == "tower":
			u.tower_data = rec["data"]
		u.owner_peer_id = int(rec["peer"])
		var parent: Node = rec.get("parent")
		if parent == null or not is_instance_valid(parent):
			parent = get_tree().current_scene
		if parent == null:
			continue
		parent.add_child(u)
		u.global_position = rec["pos"]
		n += 1
	round_graveyard.clear()
	if n > 0:
		print("【回合复原】重建我方单位 ", n, " 个 ✓（兵/塔 原地 ✓）")

func on_round_end(reason: String) -> void:
	# ① 清空场地 ✓（所有敌人 + Boss ✓）
	var cleared := 0
	for e in get_tree().get_nodes_in_group("enemies"):
		if e != null and is_instance_valid(e):
			e.queue_free()
			cleared += 1
	for b in get_tree().get_nodes_in_group("bosses"):
		if b != null and is_instance_valid(b):
			b.queue_free()
			cleared += 1
	# ② 我方英雄**原地复原** ✓
	if hero_states != null:
		hero_states.revive_all_in_place()
	# ③ 兵 / 塔**原地重建** ✓（批 4.5 ✓）
	revive_graveyard()
	print("【回合结束】", reason, " 清场 ", cleared, " 只 ✓ 英雄已原地复原 ✓ 兵/塔已重建 ✓")

func _check_game_over() -> void:
	if _game_over_fired:
		return
	for pid in players.keys():
		var pl: PlayerData = players.get(pid)
		if pl != null and pl.is_defeated():
			_game_over_fired = true
			print("【游戏失败】玩家 ", pid, " 生命值归零 ✓")
			EventBus.game_over.emit()
			return

# 怪物死亡的唯一结算点。**一个信号带全信息**（金币 / 经验 / 位置），怪自己不碰 GameManager。
# 金币：无条件给本地玩家（第四刀语义，等多人归属统一）。
# 经验：按死亡位置半径分发，见 distribute_exp。
func _on_enemy_died(gold_drop: int, exp_drop: int, position: Vector2) -> void:
	# 【批 6.20】击杀金币 +N ✓（用户表：`大鱼吃小鱼：击杀金币+50` ✓）
	var _kg: int = int(_local_stat(StatBlock.StatType.KILL_GOLD))
	add_gold(gold_drop + _kg)
	distribute_exp(exp_drop, position)
	grow_training_counters(1)     # 【批 34-I】修炼值：每次击杀 +1 ✓
	refresh_unlocks_all("kill")   # 【批 34-F】击杀事件 → 重评估（计数类解锁 ✓）

# ---------- 【批 34-F】解锁重评估的统一入口（UI 不要自己调 ✗）----------

func _on_wave_started_unlocks(_wave_index: int) -> void:
	refresh_unlocks_all("wave_started")

func _on_wave_cleared_unlocks(_wave_index: int) -> void:
	on_round_end("wave_cleared")   # 【批 4】回合胜利 → 清场 + 复原 ✓
	grow_training_counters(10)    # 【批 34-I】修炼值：波次结算 +10 ✓
	refresh_unlocks_all("wave_cleared")

# 【批 34-I】**修炼值增长**的唯一入口 ✓（用户表备注：每次击杀+1 / 波次结算+10 ✓）
#   每张**武学卡**（词条含「武功秘籍」）各自加 ✓ 且**额外 + 修炼速度** ✓（固定值 ✓ 不享受其它加成 ✓）
#   联机 ✓：每玩家的卡各自加 ✓ 修炼速度读各自英雄的属性 ✓ → 不需要同步 ✓
func grow_training_counters(base_amount: int) -> void:
	if base_amount == 0:
		return
	for h in get_tree().get_nodes_in_group("heroes"):
		if not (h is Node2D) or not is_instance_valid(h):
			continue
		var pid := -1
		if h.has_method("owner_peer_id"):
			pid = int(h.owner_peer_id())
		if pid < 0:
			continue
		var pl = players.get(pid)
		if pl == null or pl.talent_slot == null:
			continue
		# 修炼速度（读英雄重算后的最终值 ✓ 铁律：不用拷贝字段 ✗）
		var speed := 0
		var st = h.get("stats")
		if st != null and st is StatBlock:
			speed = int(round(float((st as StatBlock).get_final(StatBlock.StatType.TRAINING_SPEED))))
		var gain: int = base_amount + speed
		var slot: TalentSlot = pl.talent_slot
		for card in slot.cards + slot.removed_cards:
			if card == null:
				continue
			if card.tags.has("武功秘籍"):
				slot.add_card_counter(String(card.id), gain)

# 给**所有玩家**的池子重评估 ✓（每玩家独立 ✓ 联机不用同步 ✓）
# 返回：本地玩家本次新解锁的卡（UI 提示用 ✓）
func refresh_unlocks_all(event: String = "acquire") -> Array[CardData]:
	var local_added: Array[CardData] = []
	for pid in players.keys():
		var pl = players[pid]
		if pl == null or pl.pool == null or pl.talent_slot == null:
			continue
		var added: Array[CardData] = pl.pool.refresh_unlocks(pl.talent_slot, event)
		if pid == LOCAL_PEER_ID:
			local_added = added
	if not local_added.is_empty():
		EventBus.talent_slot_updated.emit(talent_slot.cards)
	return local_added

# 【批 34-F】获得一张天赋卡的**唯一核心入口** ✓（抽卡选卡 / 效果给卡 / 复制 都走这里 ✓）
#   ⚠️ 不进池 ✓ —— add_card 直接进已拥有 ✓（用户规则：效果给的卡不经过池子 ✓）
func grant_card(card: CardData) -> bool:
	return grant_card_for(LOCAL_PEER_ID, card)

# 【解耦 · 2026-10-25】按玩家给卡 ✓（效果结算按归属玩家走这里 ✓ grant_card 是它的本地玩家快捷入口 ✓）
func grant_card_for(peer_id: int, card: CardData) -> bool:
	if card == null:
		return false
	var p: PlayerData = players.get(peer_id)
	if p == null or p.talent_slot == null:
		return false
	if not p.talent_slot.add_card(card):
		return false
	# 【批 6.26】**诊断** ✓：用户报「一次给了 10 张绝世」✗ 但 `GrantCardEffect` 的打印没出现 ✗
	#   → 说明是**另一个调用者** ✓ 这里打调用栈 ✓ 下次复现把这几行发我 ✓
	print("【grant_card】", card.card_name, " | 栈：", get_stack().slice(0, 4))
	if peer_id == LOCAL_PEER_ID:
		EventBus.card_drawn.emit(card)
	# 【批 34-H】**卡身动作**在「获得时」执行 ✓（例：破碎虚空「获取后将问道长生加入卡池」✓）
	if card.actions != null and not card.actions.is_empty():
		for a in card.actions:
			if a != null:
				a.execute({"caster": null, "card": card})
	refresh_unlocks_all("acquire")   # 拿到新卡 → 可能解锁后续卡 ✓
	return true

# 经验分发：以 center 为圆心、EXP_SHARE_RADIUS 为半径，**范围内每个英雄各得全额**（不平分）。
# 半径内没有英雄 → 丢弃（不兜底给本地玩家）。基地不是英雄，不拿经验。
# 走 Hero.add_exp() —— 它会重算属性并广播 hero_exp_changed / hero_leveled_up。
func distribute_exp(amount: int, center: Vector2) -> void:
	if amount <= 0:
		return
	for h in get_tree().get_nodes_in_group("heroes"):
		if not (h is Node2D) or not is_instance_valid(h):
			continue
		if (h as Node2D).global_position.distance_to(center) > EXP_SHARE_RADIUS:
			continue
		if h.has_method("add_exp"):
			# 【批 34】「经验获取」属性（天赋包）✓ 池内存小数（0.6 = +60%）✓ 没有 stats 时按 1.0 ✓
			var exp_mult := 1.0
			var st = h.get("stats")
			if st != null and st is StatBlock:
				exp_mult = 1.0 + float((st as StatBlock).get_final(StatBlock.StatType.EXP_GAIN))
			h.add_exp(int(round(float(amount) * exp_mult)))

# 建一个玩家的对局数据。开局金币从 Economy.STARTING_GOLD 取（数值不在这里硬编码）。
# 【解耦 · 2026-10-25 蓝图B 前置】升公开 ✓ —— 自检/多人扩位都要建玩家 ✓ 它本就是合法 API ✗ 不是实现细节 ✗
func create_player(peer_id: int) -> PlayerData:
	var p := PlayerData.new()
	p.peer_id = peer_id
	p.gold = Economy.STARTING_GOLD
	p.pool = CardPool.new()
	p.talent_slot = TalentSlot.new()
	return p

# 单机唯一的玩家。UI / 英雄属性计算都通过它拿 PlayerData（天赋格挂在上面）。
func get_local_player() -> PlayerData:
	return players.get(LOCAL_PEER_ID)

# ---- 单机兼容入口 ----
# 这些只是转发到本地玩家的 PlayerData，不再是第二份数据源（避免 gold 存两处）。

var gold: int:
	get:
		var p := get_local_player()
		return 0 if p == null else p.gold
	set(value):
		var p := get_local_player()
		if p != null:
			p.gold = value

var pool: CardPool:
	get:
		var p := get_local_player()
		return null if p == null else p.pool

var talent_slot: TalentSlot:
	get:
		var p := get_local_player()
		return null if p == null else p.talent_slot

# 基地被摧毁 → 该玩家进入游侠模式（不是失败，游戏继续）
# 见 DESIGN「六、多玩家、多基地与游侠模式」
func on_player_base_destroyed(peer_id: int) -> void:
	var p: PlayerData = players.get(peer_id)
	if p == null:
		return
	# 【批 5】基地已改成**无敌出兵点** ✓ 正常流程下不会被毁 ✗
	#   这里只保留**兼容入口** ✓（旧测试/其他模式会直接调 ✓）—— **不再进游侠模式** ✗（用户：游侠模式不需要了 ✓）
	p.base_hp = 0.0
	p.base_alive = false
	EventBus.player_base_destroyed.emit(peer_id)

# 【批 3 · 2026-10-24】玩家点「准备就绪」✓（用户：全体玩家点准备 → 倒计时提前进入下一波 ✓）
#   单机 = 只有本地玩家 ✓ 点了就开 ✓；多人 = 等所有人 ✓
#   ⚠️ 只在**备战阶段**有效 ✓（战斗中点了不算 ✗）
func set_player_ready(peer_id: int = -1) -> bool:
	var pid: int = LOCAL_PEER_ID if peer_id < 0 else peer_id
	var p: PlayerData = players.get(pid)
	if p == null or wave_manager == null:
		return false
	if not wave_manager.in_prep or wave_manager.finished:
		return false
	p.ready_for_next_wave = true
	if wave_manager.all_players_ready():
		print("【全体准备就绪】提前进入下一波 ✓")
		wave_manager.start_next_wave()
	else:
		print("【准备就绪】玩家 ", pid, " ✓ 等其他人…")
	return true

# 增加金币（波次结算、击杀掉落时调用）
func add_gold(amount: int) -> void:
	add_gold_for(LOCAL_PEER_ID, amount)

# 【解耦 · 2026-10-25】按玩家加金币 ✓（效果结算走它：按 ActionRunner.owner_peer_of 解析归属 ✓）
#   只有本地玩家的余额变化才发 gold_changed ✓（UI 只显示本地玩家 ✓ 远端玩家不发 ✗）
func add_gold_for(peer_id: int, amount: int) -> void:
	var p: PlayerData = players.get(peer_id)
	if p == null or amount == 0:
		return
	p.gold += amount
	if peer_id == LOCAL_PEER_ID:
		EventBus.gold_changed.emit(p.gold)

# 【解耦 · 2026-10-25】UI 置灰用的**纯查询** ✓ —— 费用/免费次数规则的唯一来源 ✓
#   UI 不再自己复写 `gold < Economy.X` 这类表达式（双轨判定 ✗ 核心改规则 UI 就分叉 ✗）
func can_afford_draw() -> bool:
	var p := get_local_player()
	return p != null and p.gold >= Economy.DRAW_COST

func can_afford_refresh() -> bool:
	var p := get_local_player()
	return p != null and (free_refresh_count() > 0 or p.gold >= Economy.REFRESH_COST)

# 【解耦 · 2026-10-25】实体命令的统一入口 ✓ —— UI 只传意图 ✗ 不再直调单位方法 ✗
#   （联机 / 录像回放将来在这里收口 ✓ 实现仍在单位侧 ✓ 钱仍走 spend_gold/add_gold ✓）
func upgrade_tower(t) -> bool:
	if t == null or not is_instance_valid(t) or not t.has_method("upgrade"):
		return false
	return bool(t.upgrade())

func sell_tower(t) -> bool:
	if t == null or not is_instance_valid(t) or not t.has_method("sell"):
		return false
	return bool(t.sell())

func learn_skill_slot(hero, slot: int) -> Dictionary:
	if hero == null or not is_instance_valid(hero) or not hero.has_method("learn_skill_slot"):
		return {"ok": false, "reason": "no_hero"}
	return hero.learn_skill_slot(slot)

# 「扣钱 + 出 5 张候选」的唯一入口。
#   钱不够 / 卡池为空 → 返回空数组，且**一分钱都不扣**。
#   注意它**只管这一笔交易**，不管"现在能不能抽"——那是 draw_panel 的状态机（IDLE / CHOOSING）。
#   把这个入口收到这里，是为了让费用判定不散落在 UI 里（ARCHITECTURE 第三章：UI 不碰核心逻辑）。
func try_draw(cost: int) -> Array[CardData]:
	var p := get_local_player()
	# 【批 34-F】判「能不能抽」必须看**可抽取**（已解锁 − 曾拥有）✓ 直接看 unlocked_cards 会误判 ✗
	if p == null or p.pool == null or p.talent_slot == null or not p.pool.has_available(p.talent_slot):
		return []
	if not spend_gold(cost):
		return []
	var cards: Array[CardData] = p.pool.draw_five(p.talent_slot, _local_luck())
	return cards

# 【批 34-M】本地英雄的幸运 ✓（影响 SP/EX 出现率 ✓）
# 【批 6.20】**读本地玩家某个属性** ✓（与 `_local_luck` 同款 ✓ 取所有英雄里的最大值 ✓）
#   ⚠️ 为什么取 max 不是 sum ✗：卡挂在**玩家**（`TalentSlot`）上 ✓ 每个英雄看到的都是同一份 ✓ → sum 会按英雄数翻倍 ✗
func _local_stat(stat: int) -> float:
	var best := 0.0
	for h in get_tree().get_nodes_in_group("heroes"):
		if h == null or not is_instance_valid(h):
			continue
		if h.get("hero_progress") == null:
			continue
		if int(h.hero_progress.owner_peer_id) != LOCAL_PEER_ID:
			continue
		var st = h.get("stats")
		if st == null:
			continue
		best = maxf(best, float((st as StatBlock).get_final(stat)))
	return best

func _local_luck() -> float:
	for h in get_tree().get_nodes_in_group("heroes"):
		if h != null and is_instance_valid(h) and h.has_method("luck"):
			var pid_h: int = 0 if h.get("hero_progress") == null else h.hero_progress.owner_peer_id
			if pid_h == LOCAL_PEER_ID:
				return float(h.luck())
	return 0.0

# 【批 34-S】**刷新**的唯一核心入口 ✓（用户表：`每回合+1刷新次数` ✓）
#   ㉠ **免费次数优先** ✓（`TalentSlot.counters["刷新次数"]` ✓ 用掉一个 ✓ 不扣金币 ✓）
#   ㉡ 没免费次数 → 走原来的扣金币 ✓（行为与之前完全一致 ✓ 零迁移 ✓）
func try_refresh(cost: int) -> Array[CardData]:
	var p := get_local_player()
	if p == null or p.pool == null or p.talent_slot == null:
		return []
	if not p.pool.has_available(p.talent_slot):
		return []
	if p.talent_slot.get_counter("刷新次数") > 0:
		p.talent_slot.add_counter("刷新次数", -1)
		print("【免费刷新】剩余 ", p.talent_slot.get_counter("刷新次数"), " 次")
		return p.pool.draw_five(p.talent_slot, _local_luck())
	if not spend_gold(cost):
		return []
	return p.pool.draw_five(p.talent_slot, _local_luck())

# 【批 34-S】免费刷新剩余次数 ✓（UI 显示用 ✓）
func free_refresh_count() -> int:
	var p := get_local_player()
	if p == null or p.talent_slot == null:
		return 0
	return p.talent_slot.get_counter("刷新次数")

# 消耗金币（抽卡、刷新、建造时调用）
func spend_gold(amount: int) -> bool:
	var p := get_local_player()
	if p == null:
		return false
	if p.gold >= amount:
		p.gold -= amount
		EventBus.gold_changed.emit(p.gold)
		return true
	return false
