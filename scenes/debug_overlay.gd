# scenes/debug_overlay.gd
# 【调试】把每个单位的**碰撞体积**画成矢量圆 ✓（用户要求：能看见碰撞体 ✓）
#   开关：F6 ✓（由 main.gd 切 visible ✓）
#   ⚠️ 纯表现层 ✓ 不参与任何结算 ✗ 不碰游戏状态 ✗
class_name DebugOverlay
extends Node2D

# 各组颜色（一眼分辨 ✓）
const COL_BY_GROUP := {
	"heroes": Color(0.2, 0.9, 1.0, 0.9),     # 青 = 英雄
	"soldiers": Color(0.3, 1.0, 0.4, 0.9),   # 绿 = 兵
	"building": Color(1.0, 0.85, 0.2, 0.9),  # 黄 = 塔/基地
	"enemies": Color(1.0, 0.25, 0.25, 0.9),  # 红 = 敌人
}

# 半径上限 ✓ —— 排除受击盒(40) / 感知圈(250) 这类大圆 ✗（只画**本体碰撞圆** ✓）
const MAX_BODY_RADIUS := 30.0

func _process(_delta: float) -> void:
	if visible:
		queue_redraw()   # 每帧重画（单位在动 ✓）

func _draw() -> void:
	for grp in COL_BY_GROUP.keys():
		var col: Color = COL_BY_GROUP[grp]
		for n in get_tree().get_nodes_in_group(grp):
			if not (n is Node2D) or not is_instance_valid(n):
				continue
			var r := _body_radius(n)
			if r <= 0.0:
				continue
			var p: Vector2 = (n as Node2D).global_position
			var local := to_local(p)
			draw_circle(local, r, col, false, 1.5)          # 圆环 ✓
			draw_circle(local, 2.0, col, true)              # 圆心点 ✓（好判断是否重叠 ✓）

# 找**本体**碰撞圆 ✓：取该单位所有 CircleShape2D 里**最小**的那个 ✓
#   （英雄有 16 本体 / 18 受击 / 40 攻击 / 250 感知 ✓ → 最小 = 本体 ✓）
func _body_radius(unit: Node) -> float:
	var best := INF
	for c in unit.get_children():
		if not (c is CollisionShape2D):
			continue
		var sh = (c as CollisionShape2D).shape
		if sh is CircleShape2D:
			var r: float = (sh as CircleShape2D).radius
			if r > 0.0 and r <= MAX_BODY_RADIUS and r < best:
				best = r
	return 0.0 if best == INF else best