# scripts/map/game_map.gd
# 关卡地形：**固定路线 + 禁建区**，一处数据两个用途。
#
# 【为什么一处数据】折线既是怪的路径（途经点），也是禁建区的中心线。分开存必然漂移——
#   改了路忘了改禁建区，就会出现「塔能建在路上」或者「路外也不让建」。所以只有这一份。
#
# 【为什么不做寻路】DESIGN §四.2：怪有固定路线，玩家有地形优势。老项目（aaa01/IronEmpire）
#   就是这么做的：怪沿硬编码折线走（enemy.gd 的 _follow_path），路面同时是禁建区
#   （GameMap.is_buildable）→ 「塔墙把怪堵死」这个局面从规则上**不可能构造出来**。
#   我们这边塔可以自由放置（第九刀），所以更需要这条禁建规则，而不是给怪加寻路。
#
# 【⚠️ 数据落点：折线现在摆在 scenes/main.tscn 的 GameMap 节点上】
#   将来关卡系统落地时，这份数据要搬到**关卡场景**里（一个关卡一份，GameMap 只是承载它的节点，
#   类本身不用改）。搬家时记得同步两处消费者：CameraRig 的 bounds、SpawnGate 的 path_index。
#
# 【纯数据 + 查询】不写游戏逻辑：不移动、不生成、不管战斗。_draw 只是把折线画出来给人看。
class_name GameMap
extends Node2D

@export_group("路线（一处数据两个用途：怪的途经点 + 禁建区中心线）")
# 多条折线：单机只用第 0 条；多人时每个出怪口一条（一开始就做成数组，成本几乎为零）。
# 编辑器里直接改坐标（画布拖点不做——单机只有一条折线，改 .tscn 更快）。
@export var paths: Array[PackedVector2Array] = []
# 路带半宽（像素）：路面 = 折线 ± road_half。
# 52 是从老项目搬来的起点：我们塔半径 30 > 老项目 26，单位尺寸同量级，可以直接搬。
@export var road_half: float = 52.0
# 禁建间隙：建筑中心离**路带边缘**还要留这么多。
# 禁建判据 = 点到折线距离 < road_half + road_build_gap + 建筑半径。
# 52 + 18 + 30 = 100 → 塔心离路中心线要 100px 才让建；而塔射程 280 远大于 100，
# 所以**贴边建的塔照样完整覆盖路面**：能形成防线，但封不死路。
@export var road_build_gap: float = 18.0

@export_group("相机")
# 相机可移动范围。CameraRig 有 GameMap 时用它覆盖自己的兜底 bounds。
@export var world_bounds: Rect2 = Rect2(-1400, -900, 1900, 1500)

@export_group("绘制（只负责画）")
@export var draw_enabled: bool = true
@export var road_color: Color = Color("6b5a3c")

func _enter_tree() -> void:
	# 在 _enter_tree 里入组，不在 _ready：同层兄弟的 _ready 顺序 = 场景里的顺序，
	# CameraRig 可能排在本节点之前 —— 入组要趁早，别等自己的 _ready。
	add_to_group("game_map")

func _ready() -> void:
	z_index = -10   # 压在所有单位下面（老项目 GameMap 也是 -10）
	queue_redraw()

# ---------- 查询（只回答"能不能"和"是多少"，不做决定）----------

# 第 index 条折线。越界返回**空数组**（调用方按"没有路线"处理，不要报错——
# 自检会故意传 9 来验这条）。
func path_points(index: int) -> PackedVector2Array:
	if index < 0 or index >= paths.size():
		return PackedVector2Array()
	return paths[index]

func bounds() -> Rect2:
	return world_bounds

# 能在这里放建筑吗：**离每一条折线都够远**。
# 公式照搬老项目 GameMap.is_buildable：点到折线距离 >= road_half + road_build_gap + 建筑半径。
func is_buildable(pos: Vector2, build_radius: float) -> bool:
	var need: float = road_half + road_build_gap + build_radius
	return dist_to_paths(pos) >= need

# 点到**所有**折线的最近距离。没有折线时返回 INF（= 到处都能建）。
func dist_to_paths(pos: Vector2) -> float:
	var best := INF
	for path in paths:
		best = minf(best, dist_to_path(pos, path))
	return best

# 点到一条折线的最近距离：逐段投影取最近。
# 【公式来源】老项目 GameMap.dist_to_road()（aaa01/IronEmpire/scripts/map/game_map.gd:43-53）——
#   逐段投影 + clamp(t, 0, 1) 是"点到线段距离"的标准解法，已经是实测过的写法，不另造一套。
static func dist_to_path(pos: Vector2, path: PackedVector2Array) -> float:
	if path.size() == 0:
		return INF
	if path.size() == 1:
		return pos.distance_to(path[0])
	var best := INF
	for i in range(path.size() - 1):
		var a: Vector2 = path[i]
		var b: Vector2 = path[i + 1]
		var ab := b - a
		var t := clampf((pos - a).dot(ab) / maxf(0.001, ab.length_squared()), 0.0, 1.0)
		best = minf(best, pos.distance_to(a + ab * t))
	return best

# ---------- 绘制（只负责画）----------

# 三层：禁建带（最宽最淡）→ 路带 → 中心线 + 拐点。
# 不需要任何美术资产；将来有地形贴图时把 _draw 换掉即可，查询接口不变。
func _draw() -> void:
	if not draw_enabled:
		return
	for path in paths:
		if path.size() < 2:
			continue
		# ① 禁建带：路面 + 两侧间隙。虚线在这个 API 下做不了，用很淡的粗线示意。
		for i in range(path.size() - 1):
			draw_line(path[i], path[i + 1], Color(0.90, 0.40, 0.40, 0.10), (road_half + road_build_gap) * 2.0, true)
		# ② 路带：主色 + 中间压暗一点，看起来像条路
		for i in range(path.size() - 1):
			draw_line(path[i], path[i + 1], road_color, road_half * 2.0, true)
			draw_line(path[i], path[i + 1], road_color.darkened(0.18), maxf(4.0, road_half * 2.0 - 16.0), true)
		# ③ 中心线 + 拐点：关卡作者对账用（一眼看清怪会怎么拐）
		for i in range(path.size() - 1):
			draw_line(path[i], path[i + 1], Color(1.0, 1.0, 1.0, 0.25), 1.0)
		for p in path:
			draw_circle(p, 5.0, Color(1.0, 0.85, 0.35, 0.9))
