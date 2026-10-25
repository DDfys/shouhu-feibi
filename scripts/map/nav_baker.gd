# scripts/map/nav_baker.gd
# 【寻路烘培】（第十六刀批 6-A）用**官方烘培流程**把「手摆的墙」变成导航多边形。
#
# 【为什么单独一个文件 + 为什么**不写 class_name**】
#   · 上一版把这段直接写进 `game_map.gd` 后，全项目解析报
#     `Could not resolve class "GameMap", because of a parser error` ✓，而单独 `--check-only` 又是干净的 ✓
#     → 所以这次把**有风险的新代码隔离到新文件** ✓：出问题时整段撤掉，零影响（新文件没人引用就是死文件 ✓）。
#   · **不写 `class_name`** ✗（改用 `preload` 引用 ✓，与 `scenes/ui/info_tip.gd` 同款）
#     → 不碰 `.godot/global_script_class_cache.cfg` ✓ 也就没有「类表/解析器」那条链路可踩 ✓。
#
# 【API 依据（官方 XML 逐字核实过 ✓）】
#   · `NavigationMeshSourceGeometryData2D.add_traversable_outline(PackedVector2Array)` —— 可行走区 ✓
#   · `NavigationMeshSourceGeometryData2D.add_obstruction_outline(PackedVector2Array)` —— **障碍区** ✓
#     ⚠️ 这是**语义化**接口 ✓：说「这块是墙」就行，**不再需要靠轮廓绕向让解析器猜** ✗
#     —— 上一版卡死的正是后者（`make_polygons_from_outlines()` 在 4.7 带洞稳定返回 0 块 ✓）
#   · `NavigationServer2D.bake_from_source_geometry_data(np, src)` —— **不传 callback 就是同步** ✓
#   · ⚠️ `NavigationServer2D.map_force_update()` 已废弃 ✗ → 不许调 ✓；烘完等**一个物理帧**让导航地图同步 ✓
#
# 【坐标空间（上一版真踩过 ✗）】多边形属于 `NavigationRegion2D` ✓ → 一切几何都在**地图局部空间** ✓；
#   墙是 `GameMap` 的**兄弟节点** → 必须 `map.to_local(墙的世界坐标)` 换算 ✓
#   （直接用 `global_position` 的话，主场景在自检里被整体搬走后墙会全落在框外 → 挖洞全失败 ✓）

extends RefCounted

const DEFAULT_AGENT_RADIUS := 20.0   # 【批 6.7】必须**大于**最大单位碰撞半径 ✗
#   英雄 BodyShape=16 ✗ 原来是 14 ✗ → **路径离墙 14、英雄半径 16** ✓ → 差 2px 撞墙 ✓
#   → 被 `move_and_slide` 推着走 = 用户看到的「漂移 / 漂一点点」✗
const DEFAULT_MARGIN := 24.0         # 外框往里收一点 ✓ 别贴边
# 场上所有墙的**多边形**（**地图局部空间** ✓）。与 `GameMap.walls()` 同口径，但这里自给自足 ✓
#   ⚠️ 【批 6.11 修】**必须取旋转后的四个角** ✗ —— 旧版用 `sh.size` 造 `Rect2` ✗ **无视 rotation** ✗
#   而 `main.tscn` 的 6 面墙**全是旋转的** ✓（rotation=0.6947 / -0.257 / -1.0751 ✓）→ 旧版挖的洞是歪的 ✗
#   → 导航网格的洞和真墙对不上 ✓ → 英雄按假洞绕 ✓ → 一头撞真墙 ✓ → 卡住 ✓（用户实测 ✓）
static func walls_local(map) -> Array:
	var out: Array = []
	if map == null or not is_instance_valid(map):
		return out
	var parent = map.get_parent()
	if parent == null:
		return out
	# 世界 → 地图局部 的完整变换（含旋转 ✓）
	var to_map: Transform2D = map.get_global_transform().affine_inverse()
	for c in parent.get_children():
		if not (c is StaticBody2D):
			continue
		for sub in c.get_children():
			if not (sub is CollisionShape2D):
				continue
			var sh = (sub as CollisionShape2D).shape
			if not (sh is RectangleShape2D):
				continue
			var sz: Vector2 = (sh as RectangleShape2D).size * (sub as CollisionShape2D).global_scale
			if sz.x <= 1.0 or sz.y <= 1.0:
				continue
			# ★ 四个角走**完整变换** ✓（旋转/缩放都算进去 ✓）
			var xf: Transform2D = to_map * (sub as CollisionShape2D).get_global_transform()
			var hw: Vector2 = sz * 0.5
			var poly := PackedVector2Array([
				xf * Vector2(-hw.x, -hw.y),
				xf * Vector2(hw.x, -hw.y),
				xf * Vector2(hw.x, hw.y),
				xf * Vector2(-hw.x, hw.y),
			])
			out.append({"poly": poly, "node": c, "ctr": xf.origin})
	# 【批 6.14】**塔也要进网格** ✓ —— 旧版只扫 `StaticBody2D` ✗，而塔是 `Tower`(CharacterBody2D) ✗
	#   → 网格里没有塔 ✓ → 单位按「没塔的网格」直线走 ✓ → 撞塔卡死 ✓（用户实测 `→ Tower[building]` ✓）
	#   ⚠️ **基地不扫** ✗ —— 基地是出兵点 ✓ 兵从它身体里出来 ✓ 扫进去会把出兵点堵死 ✗（基地是 `Base` ✓ 塔是 `Tower` ✓）
	for t in map.get_tree().get_nodes_in_group("building"):
		if not (t is Tower) or not is_instance_valid(t):
			continue
		for sub2 in t.get_children():
			if not (sub2 is CollisionShape2D):
				continue
			var sh2 = (sub2 as CollisionShape2D).shape
			if not (sh2 is CircleShape2D):
				continue
			var r2: float = (sh2 as CircleShape2D).radius * (sub2 as CollisionShape2D).global_scale.x
			if r2 <= 1.0:
				continue
			# 圆 → 用 8 边形近似 ✓（多边形接口只吃折线 ✓）
			var xf2: Transform2D = to_map * (sub2 as CollisionShape2D).get_global_transform()
			var circ := PackedVector2Array()
			for k in range(8):
				var ang2: float = float(k) * TAU / 8.0
				circ.append(xf2 * Vector2(cos(ang2), sin(ang2)) * r2)
			out.append({"poly": circ, "node": t, "ctr": xf2.origin})
	return out

static func _outline(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)])

# 造多边形：外框可走 ✓ + 每面墙是障碍 ✓。返回 null = 没有可用几何（调用方按直线走 ✓ 老行为 ✓）
static func build_polygon(map, margin: float = DEFAULT_MARGIN, agent_radius: float = DEFAULT_AGENT_RADIUS) -> NavigationPolygon:
	if map == null or not is_instance_valid(map):
		return null
	var b: Rect2 = map.bounds().grow(-margin)
	if b.size.x <= 64.0 or b.size.y <= 64.0:
		return null
	var src := NavigationMeshSourceGeometryData2D.new()
	src.add_traversable_outline(_outline(b))
	var walls := walls_local(map)
	for w in walls:
		# 【批 6.11】直接用**旋转后的四个角** ✓（旧版 `_outline(rect)` 会丢掉 rotation ✗）
		src.add_obstruction_outline(w["poly"])
	var np := NavigationPolygon.new()
	np.agent_radius = agent_radius
	NavigationServer2D.bake_from_source_geometry_data(np, src)
	return np

# 建（或重建）导航区域 ✓ 幂等 ✓ 关卡里加/删墙后随时可再调 ✓
static func rebuild(map, margin: float = DEFAULT_MARGIN) -> NavigationRegion2D:
	var np := build_polygon(map, margin)
	if np == null:
		return null
	var region: NavigationRegion2D = map.get_node_or_null("NavRegion")
	if region == null:
		region = NavigationRegion2D.new()
		region.name = "NavRegion"
		map.add_child(region)
	region.navigation_polygon = np
	region.enabled = true
	print("[NavBaker] 多边形 ", np.get_polygon_count(), " 块｜轮廓 ", np.get_outline_count(), " 条｜墙 ", walls_local(map).size(), " 面")
	return region
