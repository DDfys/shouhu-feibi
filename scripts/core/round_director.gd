# scripts/core/round_director.gd
# 【解耦 · 2026-10-25 蓝图B 第一刀】**回合结算域** —— 从 game_manager.gd 拆出 ✓
#   管：玩家生命扣减入口之外的全部回合结算 —— 我方全灭判定 / 回合失败 / 游戏结束判定 /
#       兵塔死亡墓地 / 回合结束的清场与原地复原。
#   RefCounted ✓ 没有 _process —— 由 GameManager._process 每帧调 tick(delta) 驱动（与 WaveManager 同构 ✓）。
#   对外 API（roster_state / apply_round_failure / on_round_end / record_dead_unit / round_graveyard）
#   在 GameManager 上保留**转发壳** ✓ —— soldier / tower / 自检的既有调用零改动 ✓。
#   与 WaveManager 的分工：WaveManager 管「波次推进」（备战→开波→清空）✓ 本类管「回合胜负结算 + 场地复原」✓。
class_name RoundDirector
extends RefCounted

const ROUND_CHECK_INTERVAL := 1.0   # 每 1 秒判一次「我方全灭」。⚠️ 1 秒不是性能优化 ✗ —— 一次组扫描是微秒级 ✓
                                     #   选 1 秒是为了**容错** ✓（死亡节点当帧还在树里 ✓ 未来 60 秒重生英雄也需要窗口 ✓ 用户拍板 ✓）
var check_acc: float = 0.0
var game_over_fired: bool = false

# 【批 4.5】兵/塔的**死亡记录**：白板 + 位置 + 归属 + 父节点 → 回合结束时**按记录原地重建** ✓
#   ⚠️ 联机 ✓：记录里带 peer_id ✓ 每玩家各自的单位 ✓ 不用同步 ✓
const UNIT_SCENES := {
	"soldier": "res://scenes/units/soldier.tscn",
	"tower": "res://scenes/units/tower.tscn",
}
var graveyard: Array[Dictionary] = []   # 本回合死亡的我方单位 ✓

# 每帧由 GameManager._process 调（RefCounted 没有 _process ✗ 必须有人推它 ✓）
func tick(delta: float) -> void:
	check_acc += delta
	if check_acc >= ROUND_CHECK_INTERVAL:
		check_acc = 0.0
		check_round_failure()

# 我方战斗单位统计 ✓ 返回 {living, revivable} ✓
#   ⚠️ **无敌单位不计入** ✓（基地是无敌出兵点 ✓ 不吸引仇恨/不参与失败 ✓）
#   ⚠️ **已进删除队列的不计** ✓（死亡当帧还在树里 ✗ 会误判 ✓）
func roster_state() -> Dictionary:
	var living := 0
	var revivable := 0
	for g in ["unit", "building", "heroes"]:
		for n in GameManager.get_tree().get_nodes_in_group(g):
			if n == null or not is_instance_valid(n) or n.is_queued_for_deletion():
				continue
			# ⚠️ 不能 `bool(n.get(...))` ✗ —— 没有该属性的节点返回 null ✓ `bool(null)` 报错 ✗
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

func check_round_failure() -> void:
	if GameManager.wave_manager == null or game_over_fired:
		return
	if GameManager.wave_manager.in_prep or GameManager.wave_manager.finished or GameManager.wave_manager.round_failed_this_round:
		return
	var st := roster_state()
	if int(st["living"]) == 0 and int(st["revivable"]) == 0:
		apply_round_failure("all_dead")

# 回合失败 ✓（扣血 + 交给 WaveManager 进下一轮备战 ✓）
#   ⚠️ 批 1 **不清场、不复原** ✗（那是 on_round_end ✓）
func apply_round_failure(cause: String) -> void:
	if GameManager.wave_manager == null:
		return
	var wave: int = GameManager.wave_manager.wave_index
	var enemy_alive: int = GameManager.wave_manager.alive_enemy_count()
	var boss_round: bool = WaveManager.is_boss_wave(wave)
	if boss_round:
		# Boss 回合失败 → **所有玩家各扣「波数」** ✓（用户 ✓）
		for pid in GameManager.players.keys():
			GameManager.damage_player(int(pid), wave)
	else:
		# 普通回合失败 → **只扣自己** ✓（单机 = 本地玩家；多人归属细化留批 3 ✓）
		GameManager.damage_player(GameManager.LOCAL_PEER_ID, enemy_alive + wave)
	print("【回合失败】第 ", wave, " 波 cause=", cause, " 敌人存活=", enemy_alive, " boss回合=", boss_round)
	on_round_end("round_failed")   # 【批 4】清场 + 复原 ✓
	EventBus.round_failed.emit(wave, cause)
	GameManager.wave_manager.on_round_failed()
	check_game_over()

# 死亡时调用 ✓（`Soldier.die()` / `Tower.die()` 在 queue_free 之前调 ✓ 经 GameManager 转发壳进来 ✓）
func record_dead_unit(kind: String, data: Resource, pos: Vector2, peer_id: int, parent: Node) -> void:
	if data == null:
		return
	graveyard.append({
		"kind": kind,
		"data": data,
		"pos": pos,
		"peer": peer_id,
		"parent": parent,
	})

# 回合结束 → 逐个**原地重建** ✓（父节点还在就挂回去 ✓ 不在就挂到场景根 ✓）
func revive_graveyard() -> void:
	var n := 0
	for rec in graveyard:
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
			parent = GameManager.get_tree().current_scene
		if parent == null:
			continue
		parent.add_child(u)
		u.global_position = rec["pos"]
		n += 1
	graveyard.clear()
	if n > 0:
		print("【回合复原】重建我方单位 ", n, " 个 ✓（兵/塔 原地 ✓）")

func on_round_end(reason: String) -> void:
	# ① 清空场地 ✓（所有敌人 + Boss ✓）
	var cleared := 0
	for e in GameManager.get_tree().get_nodes_in_group("enemies"):
		if e != null and is_instance_valid(e):
			e.queue_free()
			cleared += 1
	for b in GameManager.get_tree().get_nodes_in_group("bosses"):
		if b != null and is_instance_valid(b):
			b.queue_free()
			cleared += 1
	# ② 我方英雄**原地复原** ✓
	if GameManager.hero_states != null:
		GameManager.hero_states.revive_all_in_place()
	# ③ 兵 / 塔**原地重建** ✓（批 4.5 ✓）
	revive_graveyard()
	print("【回合结束】", reason, " 清场 ", cleared, " 只 ✓ 英雄已原地复原 ✓ 兵/塔已重建 ✓")

func check_game_over() -> void:
	if game_over_fired:
		return
	for pid in GameManager.players.keys():
		var pl: PlayerData = GameManager.players.get(pid)
		if pl != null and pl.is_defeated():
			game_over_fired = true
			print("【游戏失败】玩家 ", pid, " 生命值归零 ✓")
			EventBus.game_over.emit()   # 【emit 点 ①】玩家血归零（另一个合法点在 hero_state_tracker 救援窗口 ✓）
			return
