# scripts/map/nav_boot.gd
# 开局给地图烘一次导航（第十六刀批 6-A ✓ 挂在 main.tscn 的 World 下 ✓）。
#
# 【为什么不写进 game_map.gd】**隔离风险** ✗：上一版把烘培写进 `game_map.gd` 后，全项目解析报
#   `Could not resolve class "GameMap", because of a parser error` ✓（而单文件 `--check-only` 又是干净的 ✓）。
#   现在烘培在一个**独立节点 + 独立文件**里 ✓ → 真出问题，删掉这个节点/文件即可 ✓ 老代码一行不受影响 ✓。
# 【也不写 class_name】✗ 用 preload ✓（与 scenes/ui/info_tip.gd 同款）→ 不碰类表 ✓。
extends Node

const NavBaker := preload("res://scripts/map/nav_baker.gd")

# 【批 6.14】**重烤入口** ✓ —— 建塔 / 塔死 后要重烤 ✓（塔现在会进网格 ✓）
static var last_map: Node = null

static func rebake() -> void:
	if last_map != null and is_instance_valid(last_map):
		NavBaker.rebuild(last_map)

func _ready() -> void:
	var parent := get_parent()
	if parent == null:
		return
	var map = parent.get_node_or_null("GameMap")
	if map == null:
		push_warning("[NavBoot] 没找到 World/GameMap ✓ 跳过烘培（玩家单位退回直线移动 ✓）")
		return
	last_map = map
	NavBaker.rebuild(map)
