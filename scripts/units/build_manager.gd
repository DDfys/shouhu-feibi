# scripts/units/build_manager.gd
# 建造：**放置状态 + 经济 + 合法性**。RefCounted，与 WaveManager 同构 ——
#   没有 _process（谁需要谁 tick），也**不直接碰场景**：实际生成交给 BuildSite
#   （对称于 WaveManager → SpawnGate：管理器只出决策，场景节点出实例）。
#
# 【输入不在这里】鼠标 / 键由 SelectionController 收口后转调本类的 API ——
#   同步查询（is_placing / ghost_valid）不该绕一圈信号，见 ARCHITECTURE 第十五章的输入分层。
# 【UI 不碰核心逻辑】建造面板只调 start_place / confirm_place，钱和位置都由这里判定。
class_name BuildManager
extends RefCounted

# 挡路检查要看的组：建筑（基地/塔）、单位（英雄/兵）、怪。
# 与索敌同一套做法（group + 距离），**不用 Area2D 探针**（老项目 BuildManager._overlaps 也是这么做的）。
const BLOCK_GROUPS := ["building", "unit", "enemies"]

var _placing: TowerData = null        # 当前在放哪种塔（null = 不在放置模式）
var _ghost_pos: Vector2 = Vector2.ZERO
var _ghost_valid: bool = false
var _site = null                       # BuildSite（Node2D），自己在 _ready 里注册进来

# 出怪口是自己注册的（SpawnGate.bind_gate）；对称地，建造工地也是自己注册。
func bind_site(site) -> void:
	_site = site

# ---------- 放置模式 ----------

func is_placing() -> bool:
	return _placing != null

func placing() -> TowerData:
	return _placing

func ghost_pos() -> Vector2:
	return _ghost_pos

# 预览是否可放：位置合法 **且** 钱够（不够时预览也要变红，老项目同款手感）。
func ghost_valid() -> bool:
	return _ghost_valid

# 进入放置模式。**钱不够 / 无基地 / 游侠模式 → 直接拒绝**（不进放置模式，也不扣钱）。
func start_place(data: TowerData) -> bool:
	if data == null or _site == null:
		return false
	if not can_build_now():
		return false
	if GameManager.gold < data.build_cost:
		return false
	_placing = data
	_ghost_pos = _site.initial_ghost_pos()
	_refresh_ghost()
	EventBus.build_mode_changed.emit(data.id)
	return true

func cancel_place() -> void:
	if _placing == null:
		return
	_placing = null
	_ghost_valid = false
	EventBus.build_mode_changed.emit("")

func update_ghost(pos: Vector2) -> void:
	if _placing == null:
		return
	_ghost_pos = pos
	_refresh_ghost()

# 落子。三重**复检**：进放置模式之后钱可能被花掉、基地可能被毁、位置可能变非法。
# 扣钱走 GameManager.spend_gold（钱的唯一入口），生成走 BuildSite。
# **保持放置模式**，方便连续建造（老项目同款）；右键 / Esc 退出。
func confirm_place(pos: Vector2) -> bool:
	if _placing == null:
		return false
	var data: TowerData = _placing
	if not can_build_now():
		return false
	if GameManager.gold < data.build_cost:
		return false
	if not is_valid_at(pos):
		return false
	if not GameManager.spend_gold(data.build_cost):
		return false
	var t = _site.spawn_tower(data, pos)
	_ghost_pos = pos
	_refresh_ghost()
	EventBus.tower_built.emit(data, pos)
	# 【批 6.14】塔现在**会进导航网格** ✓ → 建好要重烤 ✓ 否则单位还是会撞上它 ✗
	preload("res://scripts/map/nav_boot.gd").rebake()
	return t != null

# ---------- 合法性 ----------

# 现在能不能建造：基地还在 & 不在游侠模式。
# **PlayerData.can_build() 的唯一消费者**（第七刀埋的钩子，第九刀接上）。
func can_build_now() -> bool:
	var p: PlayerData = GameManager.get_local_player()
	return p != null and p.can_build()

# 位置是否可放。**先地形（禁建区），后重叠** —— 与老项目同序（地形判据更便宜，
# 而且「能不能站」比「有没有挤到别人」更根本）。
# 【第十刀落地】原先那句「地形落地后在这里加一条」的钩子，现在真的接上了：
#   GameMap.is_buildable(pos, build_radius) —— 路面是禁建区，所以塔墙堵死从规则上不可能。
# 找不到 GameMap 就**跳过**地形检查：不是所有场景都有地图。
func is_valid_at(pos: Vector2) -> bool:
	if _placing == null or _site == null:
		return false
	var map = _site.find_game_map()
	if map != null and not map.is_buildable(pos, _placing.build_radius):
		return false
	var blockers: Array = _site.blockers_near(pos, _placing.build_radius)
	return blockers.is_empty()

func _refresh_ghost() -> void:
	var affordable: bool = _placing != null and GameManager.gold >= _placing.build_cost
	_ghost_valid = affordable and is_valid_at(_ghost_pos)
