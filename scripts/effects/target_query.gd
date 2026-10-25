# scripts/effects/target_query.gd
# 「找范围内的单位」的**唯一实现**（第十三刀）：光环（批 1）与技能（批 2）共用。
#
# 【为什么抽出来】本刀之前，「get_nodes_in_group(组) + distance_to 比距离」在四个单位里各写了一遍
#   （enemy._nearest_in_group / soldier._nearest_enemy_in / static_attacker.nearest_enemy / hero._nearest_enemy_in_range）。
#   那些是**索敌**（要最近的一个），本文件是**范围筛选**（要范围内一批），语义不同，所以不动它们。
#
# 【阵营判定复用已有的 groups，不新增字段】怪物一律进 `enemies`（enemy.gd:116），玩家单位都不进。
#   「友方 = 不在 enemies 组里」只写在这里一处。
# 【目标集合 = units_all】= 会吃属性层的四类：英雄 / 塔 / 兵 / 怪。**基地不在里面**
#   （基地直接从白板抄数值，还没接属性层，写效果进去无效）。
class_name TargetQuery
extends RefCounted

const GROUP := "units_all"

# 是不是「会吃属性层的单位」（在组里、是 Node2D、还活着）
static func is_unit(n) -> bool:
	return n != null and is_instance_valid(n) and n is Node2D and n.is_in_group(GROUP)

static func is_enemy(n) -> bool:
	return is_unit(n) and n.is_in_group("enemies")

# 范围内的一批单位（center 必须是 Node2D）
#   friend_only = true  → 只要友军（= 不在 enemies 组里）
#   friend_only = false → 只要敌人
#   自己算不算：由调用方决定（光环算，技能看 target_filter）→ 用 include_self 控制
static func in_range(center: Node2D, radius: float, friend_only: bool, include_self: bool = true) -> Array:
	var out: Array = []
	if center == null or not is_instance_valid(center):
		return out
	var tree := center.get_tree()
	if tree == null:
		return out
	for n in tree.get_nodes_in_group(GROUP):
		if not is_unit(n):
			continue
		if n == center and not include_self:
			continue
		if is_enemy(n) == friend_only:      # friend_only=true 要非敌人；false 要敌人
			continue
		if (n as Node2D).global_position.distance_to(center.global_position) > radius:
			continue
		out.append(n)
	return out

# **线段带（胶囊）内**的一批单位：目标到线段 `from→to` 的最短距离 ≤ radius。
# 【为什么需要它】投射物 / 光束一帧能移动几十像素，只判「当前点与目标的距离」会**漏掉中间经过的敌人**；
#   用线段判定才与「飞行过程中命中」这件事一致。投射物与持续方向共用这一处实现。
static func in_capsule(from: Vector2, to: Vector2, radius: float, friend_only: bool) -> Array:
	var out: Array = []
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return out
	for n in tree.get_nodes_in_group(GROUP):
		if not is_unit(n):
			continue
		if is_enemy(n) == friend_only:
			continue
		if distance_to_segment((n as Node2D).global_position, from, to) <= radius:
			out.append(n)
	return out

# 点到线段的最短距离（唯一实现：投射物 / 光束 / 自检都用它）
static func distance_to_segment(p: Vector2, from: Vector2, to: Vector2) -> float:
	return p.distance_to(Geometry2D.get_closest_point_to_segment(p, from, to))

# 单个目标是否算「友军 / 敌人」（不查距离，只看阵营）
static func matches_side(n, friend_only: bool) -> bool:
	return is_unit(n) and (is_enemy(n) != friend_only)
