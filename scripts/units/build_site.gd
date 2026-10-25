# scripts/units/build_site.gd
# 建造工地：世界侧的「放置预览 + 塔的实例化」。
#
# 【与 SpawnGate 对称】位置由场景摆放、**自己在 _ready 里注册给管理器**（BuildManager 是 RefCounted，
#   够不着场景树；反过来本节点能拿到它）。塔生成到**本节点的父节点**（= World）。
# 【只负责画 + 生成】：钱 / 位置合法性 / 放置状态全在 BuildManager，这里不判断能不能建。
class_name BuildSite
extends Node2D

const TOWER_SCENE := "res://scenes/units/tower.tscn"
# 挡路检查的三个组（与 BuildManager.BLOCK_GROUPS 口径一致）
const BLOCK_GROUPS := ["building", "unit", "enemies"]
# 单位没有 pick_radius 时的兜底半径 —— 与 SelectionController.DEFAULT_PICK_RADIUS 同口径
const DEFAULT_BLOCKER_RADIUS := 24.0
# 间距余量：两个占地圈刚好相切也算太挤
const GAP_MARGIN := 4.0

# 预览配色（老项目同款：绿=可放 / 红=不可放）
const OK_FILL := Color(0.35, 1.0, 0.45, 0.30)
const OK_EDGE := Color(0.4, 1.0, 0.5, 0.95)
const BAD_FILL := Color(1.0, 0.25, 0.30, 0.28)
const BAD_EDGE := Color(1.0, 0.35, 0.4, 0.95)

var _icon_sprite: Sprite2D = null

func _ready() -> void:
	add_to_group("build_sites")
	visible = false   # 不在放置模式时整个工地不参与绘制
	if GameManager.build_manager != null:
		GameManager.build_manager.bind_site(self)
	else:
		push_warning("[BuildSite] GameManager.build_manager 还没建好，建造未接上")

# 预览要跟着鼠标走、还要随合法性变色 —— 只在放置模式重画（不在模式内零开销）。
func _process(_delta: float) -> void:
	var bm: BuildManager = GameManager.build_manager
	var placing: bool = bm != null and bm.is_placing()
	visible = placing
	if not placing:
		return
	_update_icon(bm.placing())
	queue_redraw()

# ---------- 生成 ----------

# 生成一座塔。**加进树之后再设 global_position**（父节点不一定在原点）。
func spawn_tower(data: TowerData, pos: Vector2):
	var scene: PackedScene = load(TOWER_SCENE)
	var t = scene.instantiate()
	t.tower_data = data
	# 单机：塔归本地玩家（单机只有一个玩家）。多玩家时这里改成按发起建造的玩家分配。
	t.owner_peer_id = GameManager.LOCAL_PEER_ID
	get_parent().add_child(t)
	t.global_position = pos
	return t

# 场景里的关卡地形。**没有就返回 null** —— 不是所有场景都有地图（自检里大量独立世界）。
# 为什么由本节点查：BuildManager 是 RefCounted，够不着场景树（与 blockers_near 同一个分工）。
func find_game_map():
	return get_tree().get_first_node_in_group("game_map")

# 附近挡路的单位（组 + 距离，**不用 Area2D**）。跳过自己与已死的（阵亡英雄不留碰撞）。
func blockers_near(pos: Vector2, radius: float) -> Array:
	var out: Array = []
	for g in BLOCK_GROUPS:
		for n in get_tree().get_nodes_in_group(g):
			if not (n is Node2D) or not is_instance_valid(n):
				continue
			if n == self:
				continue
			if n.has_method("is_dead") and n.is_dead():
				continue
			var gap: float = radius + pick_radius_of(n) + GAP_MARGIN
			if pos.distance_to((n as Node2D).global_position) < gap:
				out.append(n)
	return out

# 与 SelectionController.pick_radius_of 同口径：没有 pick_radius 就用默认半径。
func pick_radius_of(node) -> float:
	if node == null:
		return 0.0
	var v = node.get("pick_radius")
	if v == null:
		return DEFAULT_BLOCKER_RADIUS
	return float(v)

# 刚进放置模式时预览放哪：鼠标还没动过，先摆在工地自己身上（通常是原点附近），
# 一有鼠标移动就会被 update_ghost 顶掉。
func initial_ghost_pos() -> Vector2:
	return global_position

# ---------- 预览（只负责画）----------

# 塔图标：半透明贴图。没图标（或 data 为空）就只画图元。
func _update_icon(data: TowerData) -> void:
	if data == null or data.icon == null:
		if _icon_sprite != null:
			_icon_sprite.visible = false
		return
	if _icon_sprite == null:
		_icon_sprite = Sprite2D.new()
		_icon_sprite.name = "BuildGhostIcon"
		_icon_sprite.modulate = Color(1.0, 1.0, 1.0, 0.55)
		add_child(_icon_sprite)
	_icon_sprite.visible = true
	_icon_sprite.texture = data.icon
	_icon_sprite.position = to_local(GameManager.build_manager.ghost_pos())
	var w := float(data.icon.get_width())
	if w > 0.0:
		_icon_sprite.scale = Vector2.ONE * (64.0 / w)

func _draw() -> void:
	var bm: BuildManager = GameManager.build_manager
	if bm == null or not bm.is_placing():
		return
	var d: TowerData = bm.placing()
	var p := to_local(bm.ghost_pos())
	var ok: bool = bm.ghost_valid()
	var fill := OK_FILL if ok else BAD_FILL
	var edge := OK_EDGE if ok else BAD_EDGE
	# 射程圈（淡蓝，给玩家看清覆盖范围）
	draw_arc(p, d.attack_range, 0.0, TAU, 64, Color(0.5, 0.8, 1.0, 0.20), 2.0)
	# 占地圈 + 十字（绿=可放 / 红=不可放）
	draw_circle(p, d.build_radius, fill)
	draw_arc(p, d.build_radius, 0.0, TAU, 32, edge, 3.0)
	draw_line(p + Vector2(-d.build_radius, 0.0), p + Vector2(d.build_radius, 0.0), edge, 1.0)
	draw_line(p + Vector2(0.0, -d.build_radius), p + Vector2(0.0, d.build_radius), edge, 1.0)
