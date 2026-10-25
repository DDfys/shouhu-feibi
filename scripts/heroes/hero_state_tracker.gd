# scripts/heroes/hero_state_tracker.gd
# 英雄状态机与救援窗口（全队共用一份，挂成 GameManager 的子节点）。
# 状态值存在 HeroProgress 上，这里负责：
#   waiting_count 计数器、每个英雄的 5 秒复活倒计时、全员 WAITING 时的 10 秒最后救援窗口。
# 规则见 DESIGN「五、英雄状态机与失败条件」。
class_name HeroStateTracker
extends Node

const REVIVE_DELAY := 5.0     # 有基地时的复活倒计时（每个英雄一个 Timer）
const RESCUE_WINDOW := 10.0   # 全员 WAITING 的最后救援窗口（全队一个 Timer）

var waiting_count: int = 0
var rescue_timer: Timer = null

var _tracked: Array = []                 # 本局参与状态机的 HeroProgress
var _revive_timers: Dictionary = {}      # HeroProgress -> Timer
# 【批 1 · 2026-10-24 用户拍板】**英雄没有「等待救援的复活」** ✗
#   → 默认 **false** ✓：英雄死了就是死了 ✓ **只有回合结束刷新** ✓ 或**原地复活类技能/天赋** ✓
#   ⚠️ 旧行为（有基地 → 5 秒自动站起来）**保留为开关** ✓ —— 自检 E1/K5/Z51 会临时打开 ✓
var auto_revive_enabled: bool = false
# 【批 4】救援窗口开关 ✓（默认关 ✗ 用户：失败只看玩家生命值 ✓；旧自检 S3/S4 打开 ✓）
var rescue_window_enabled: bool = false

func _ready() -> void:
	# 只 connect 一次；WAITING 英雄靠这个统一信号被"捞回来"
	EventBus.revive_ability_gained.connect(_on_revive_ability_gained)

func _exit_tree() -> void:
	if EventBus.revive_ability_gained.is_connected(_on_revive_ability_gained):
		EventBus.revive_ability_gained.disconnect(_on_revive_ability_gained)

# ---------- 登记 ----------

# 新开一局：清掉上一局的登记与所有计时器。
# 【谁在用】自检的重复跑（一次进程里跑 N 遍，见 tests/selfcheck_boot.gd）；
#   将来的「重开一局」也该走这里 —— 状态机的残留比数值残留更危险（幽灵 Timer 会改状态）。
func reset_for_new_match() -> void:
	for k in _revive_timers.keys():
		var t = _revive_timers[k]
		if is_instance_valid(t):
			t.queue_free()
	_revive_timers.clear()
	_tracked.clear()
	waiting_count = 0
	if rescue_timer != null and is_instance_valid(rescue_timer):
		rescue_timer.queue_free()
	rescue_timer = null

func register(progress) -> void:
	if progress == null or _tracked.has(progress):
		return
	_tracked.append(progress)
	if progress.state == HeroProgress.HeroState.WAITING:
		waiting_count += 1
	_evaluate()

func unregister(progress) -> void:
	var i := _tracked.find(progress)
	if i == -1:
		return
	if progress.state == HeroProgress.HeroState.WAITING:
		waiting_count -= 1
	_tracked.remove_at(i)
	_clear_revive_timer(progress)
	_evaluate()

func tracked_count() -> int:
	return _tracked.size()

# ---------- 状态切换（唯一入口，自动维护计数器）----------

func set_state(progress, new_state: int) -> void:
	if progress == null or progress.state == new_state:
		return
	if progress.state == HeroProgress.HeroState.WAITING:
		waiting_count -= 1
	progress.state = new_state
	if new_state == HeroProgress.HeroState.WAITING:
		waiting_count += 1

	# 第一参是 **HeroProgress.instance_id**（每个灵魂唯一、换身体不变），不是 owner_peer_id ——
	# 同一个玩家的多个英雄必须分辨得开。main.tscn 的 HeroA / HeroB 都属玩家 0，
	# 发 peer_id 会让一个英雄死亡时把同玩家的另一只一起隐身（第八刀修的 bug）。
	EventBus.hero_state_changed.emit(progress.instance_id, new_state)
	_evaluate()

# ---------- 英雄死亡后的判定顺序 ----------

func on_hero_died(progress) -> void:
	# 1) 【批 1 改】有存活基地 → 5 秒复活 **只在开关打开时** ✓（默认关 ✗ 用户新规则）
	if auto_revive_enabled and any_base_alive():
		_begin_reviving(progress)
		return
	# 2) 无基地，但有复活技能/道具 → 消耗后立即复活
	if _consume_revive_ability(progress):
		set_state(progress, HeroProgress.HeroState.ALIVE)
		return
	# 3) 都没有 → WAITING（非终态）
	set_state(progress, HeroProgress.HeroState.WAITING)

func any_base_alive() -> bool:
	for peer_id in GameManager.players.keys():
		var p = GameManager.players[peer_id]
		if p != null and p.base_alive:
			return true
	return false

# 复活技能/道具系统不在第十二步，这里只预留入口
func _consume_revive_ability(_progress) -> bool:
	return false

func _begin_reviving(progress) -> void:
	set_state(progress, HeroProgress.HeroState.REVIVING)
	_start_revive_timer(progress)

# ---------- 5 秒复活倒计时（每个英雄一个）----------

func _start_revive_timer(progress) -> void:
	_clear_revive_timer(progress)
	var t := Timer.new()
	t.one_shot = true
	t.wait_time = REVIVE_DELAY
	t.timeout.connect(_on_revive_timeout.bind(progress))
	add_child(t)
	t.start()
	_revive_timers[progress] = t

func _clear_revive_timer(progress) -> void:
	var t: Timer = _revive_timers.get(progress)
	if t != null:
		t.queue_free()
	_revive_timers.erase(progress)

func _on_revive_timeout(progress) -> void:
	_clear_revive_timer(progress)
	# 边界规则：倒计时期间基地被毁也不取消，已经承诺的 5 秒走完就复活
	set_state(progress, HeroProgress.HeroState.ALIVE)

# 【批 4】回合结束 → **全体英雄原地复原** ✓（用户：「死亡的单位回合结束刷新 ✓ 原地复活 ✓」）
func revive_all_in_place() -> void:
	_revive_timers.clear()
	for n in get_tree().get_nodes_in_group("heroes"):
		if n == null or not is_instance_valid(n):
			continue
		if n.has_method("revive_in_place"):
			n.revive_in_place()
	waiting_count = 0

# ---------- 10 秒最后救援窗口（全队一个）----------

func _evaluate() -> void:
	if _tracked.is_empty():
		return
	# 【批 4】救援窗口**停用** ✗ —— 用户 2026-10-24：游戏失败只由**玩家生命值**决定 ✓
	#   （原来「全员 WAITING → 10 秒 → game_over」是**第二条失败路径** ✗ 会和新规则打架 ✗）
	if rescue_window_enabled and waiting_count == _tracked.size():
		start_rescue_window()
	elif rescue_timer != null and rescue_timer.time_left > 0.0:
		# 有人被救回来了 → 取消窗口
		rescue_timer.stop()

func start_rescue_window() -> void:
	if rescue_timer == null:
		rescue_timer = Timer.new()
		rescue_timer.one_shot = true
		rescue_timer.wait_time = RESCUE_WINDOW
		rescue_timer.timeout.connect(_on_rescue_window_timeout)
		add_child(rescue_timer)
	rescue_timer.start()

func _on_rescue_window_timeout() -> void:
	if _tracked.is_empty():
		return
	if waiting_count == _tracked.size():
		EventBus.game_over.emit()

func check_game_over() -> void:
	if not _tracked.is_empty() and waiting_count == _tracked.size():
		start_rescue_window()

# ---------- WAITING 不是终态：拿到新的复活途径就重新检查 ----------

func _on_revive_ability_gained() -> void:
	for progress in _tracked.duplicate():
		if progress.state != HeroProgress.HeroState.WAITING:
			continue
		if any_base_alive():
			_begin_reviving(progress)
		elif _consume_revive_ability(progress):
			set_state(progress, HeroProgress.HeroState.ALIVE)
