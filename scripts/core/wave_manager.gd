# scripts/core/wave_manager.gd
# 波次系统：准备倒计时 → 开波 → 出怪口生成 → 本波清空 → 结算 → 下一波；30 波打完胜利。
#
# RefCounted，**没有 _process** —— 由 GameManager 每帧调 tick(delta) 驱动。
# 不直接碰场景：生成交给 SpawnGate（它自己在 _ready 里注册进来），金币交给 GameManager。
class_name WaveManager
extends RefCounted

const TOTAL_WAVES := 30             # 打满 30 波 → 胜利
const PREP_SECONDS := 120.0         # 【批 1】备战 2 分钟 ✓（原 30 秒 ✓ 用户 2026-10-24 ✓；「准备」按钮可跳过 ✓）
const FIRST_WAVE_COUNT := 5         # 第 1 波怪数
const COUNT_PER_WAVE := 2           # 每波递增 → 第 30 波 63 只普通怪
# Boss 波：第 10 波第一个，之后每 5 波一次（DESIGN §四.3）。
# **规则以纯函数形式给出**（is_boss_wave），不散在 SpawnGate 或 UI 里：
#   出怪口只负责「用哪份白板生成」，波次规则只有这一处。
const BOSS_WAVE_START := 10
const BOSS_WAVE_STEP := 5
const WAVE_CLEAR_GOLD := 5000       # 每波结算给**所有存活玩家**
const CLEAR_CHECK_INTERVAL := 0.25  # 清空判定的轮询间隔（不必每帧数）

var wave_index: int = 0             # 已开始的最后一波（0 = 还没开波）
var wave_count: int = 0             # 本波生成的怪数（HUD / 自检用）
var in_prep: bool = false
var finished: bool = false
# 【批 1】**本回合是否已判失败** ✓（我方全灭 ✓）—— 防重复扣血 ✓；下一波开始自动复位 ✓
var round_failed_this_round: bool = false

var _prep_left: float = 0.0
var _tick_acc: float = 0.0
var _last_second: int = -1
var _wave_enemies: Array = []       # **只装本波生成的怪** → 判清空天然不含上一波残留
var _gate = null                    # SpawnGate（Node），由它自己注册

# 出怪口自己在 _ready 里注册进来（WaveManager 是 RefCounted，够不着场景树，只能反向注册）
func bind_gate(gate) -> void:
	_gate = gate

# 进入准备阶段。开局第一次调用就是「开始倒计时」。
func begin_prep() -> void:
	if finished:
		return
	in_prep = true
	_prep_left = PREP_SECONDS
	_last_second = -1
	# 【批 3】新备战开始 → 所有人**准备标记清零** ✓（用户：全体准备就绪才提前开 ✓）
	for pid in GameManager.players.keys():
		var pl = GameManager.players[pid]
		if pl != null:
			pl.ready_for_next_wave = false
	EventBus.wave_prep_tick.emit(_prep_left)

# 【批 3】全体玩家是否都已准备 ✓（单机 = 本地玩家一个 ✓）
func all_players_ready() -> bool:
	var n := 0
	for pid in GameManager.players.keys():
		var pl = GameManager.players[pid]
		if pl == null or pl.is_spectating:
			continue
		n += 1
		if not pl.ready_for_next_wave:
			return false
	return n > 0

# 这一波是不是 Boss 波（纯函数，便于自检直接验真值表）。
# 第 10 波第一个，之后每 5 波一次 → 10 / 15 / 20 / 25 / 30。
static func is_boss_wave(index: int) -> bool:
	return index >= BOSS_WAVE_START and (index - BOSS_WAVE_START) % BOSS_WAVE_STEP == 0

# 这一波该出多少只**普通怪**（不含 Boss）。公式的唯一出处。
static func normal_count_of(index: int) -> int:
	return FIRST_WAVE_COUNT + COUNT_PER_WAVE * maxi(0, index - 1)

# 准备按钮 / 自检直接调用：跳过准备，立刻开波。
# Boss 波：普通怪照出，**额外**加一只 Boss（不是替换、也不是只出 Boss）。
# wave_count = **本波生成总数（含 Boss）**，与 alive_in_wave() 同口径 ——
#   出怪口返回什么就是什么，避免「列表 64 只、计数却说 63」这种两个真相。
func start_next_wave() -> void:
	if finished:
		return
	in_prep = false
	wave_index += 1
	round_failed_this_round = false   # 【批 1】新一回合 ✓ 复位 ✓
	var normal_count := normal_count_of(wave_index)
	var boss: bool = is_boss_wave(wave_index)
	_wave_enemies.clear()
	if _gate != null and _gate.has_method("spawn_wave"):
		_wave_enemies = _gate.spawn_wave(normal_count, wave_index, boss)
		wave_count = _wave_enemies.size() if not _wave_enemies.is_empty() else normal_count
	else:
		wave_count = normal_count
		if _gate == null:
			push_warning("[WaveManager] 没有出怪口（SpawnGate 未注册），本波只发信号不生成怪")
	EventBus.wave_started.emit(wave_index)

# 每帧由 GameManager._process 调。RefCounted 没有 _process，所以必须有人推它。
# 准备阶段每秒广播一次倒计时；进行中每 CLEAR_CHECK_INTERVAL 轮询一次「本波是否全死」。
func tick(delta: float) -> void:
	if finished:
		return
	if in_prep:
		_prep_left -= delta
		var now := int(ceil(_prep_left))
		if now != _last_second:
			_last_second = now
			EventBus.wave_prep_tick.emit(maxf(0.0, _prep_left))
		if _prep_left <= 0.0:
			start_next_wave()
		return

	_tick_acc += delta
	if _tick_acc < CLEAR_CHECK_INTERVAL:
		return
	_tick_acc = 0.0
	if _wave_enemies.is_empty():
		return
	for e in _wave_enemies:
		if is_instance_valid(e):
			return   # 还有活的（含正在 queue_free 但本帧仍有效的）
	_on_wave_cleared()

# 本波清空：广播 → 结算金币 → 满 30 波则胜利，否则回到准备阶段。
# 注意金币发给**存活玩家**（见 _grant_wave_gold 的「存活」定义）——
# **基地被毁不再等于断粮**：游侠模式照拿（第八刀）。
func _on_wave_cleared() -> void:
	EventBus.wave_cleared.emit(wave_index)
	grant_wave_gold()
	_wave_enemies.clear()
	if wave_index >= TOTAL_WAVES:
		finished = true
		EventBus.game_victory.emit()
		return
	begin_prep()

# 【批 5 · 2026-10-24】基地已改成**无敌出兵点** ✓ 游侠模式**废除** ✗
#   → 「存活」= **非观战者** ✓（不再看 base_alive ✗ 它现在恒为 true ✓ 字段保留只为兼容 ✓）
# 【解耦 · 2026-10-25 蓝图B 前置】升公开 ✓ —— 自检直调结算入口 ✓
func grant_wave_gold() -> void:
	for pid in GameManager.players.keys():
		var p = GameManager.players[pid]
		if p != null and not p.is_spectating:
			p.gold += WAVE_CLEAR_GOLD
	# 广播本地玩家余额（UI 面板靠它刷新）
	EventBus.gold_changed.emit(GameManager.gold)

# 当前本波还剩几只（HUD / 自检）
func alive_in_wave() -> int:
	var n := 0
	for e in _wave_enemies:
		if is_instance_valid(e):
			n += 1
	return n

# 【解耦 · 2026-10-25 蓝图B 前置】本波怪清单的**只读视图** ✓ —— 自检不再直读私有字段 _wave_enemies ✗
func wave_enemies() -> Array:
	return _wave_enemies

# 【批 1】本波剩余敌人数 ✓（回合失败扣血公式要用：敌人存活 ×1 + 波数 ✓）
func alive_enemy_count() -> int:
	return alive_in_wave()

# 【批 1】**回合失败** ✓（我方战斗单位全灭 ✓ 由 GameManager 判定后调这里 ✓）
#   行为 ✓：标记本回合已失败 ✓ → **清掉本波敌人列表** ✓（否则它们之后全灭还会误触发「回合胜利」✗）
#          → 进入下一轮备战 ✓
#   ⚠️ 批 1 **不改动场上敌人** ✗（清场 / 复原是批 4 ✓ —— 现在敌人还会继续走 ✓ 但不再影响胜负 ✓）
func on_round_failed() -> void:
	if finished:
		return
	round_failed_this_round = true
	_wave_enemies.clear()
	begin_prep()
