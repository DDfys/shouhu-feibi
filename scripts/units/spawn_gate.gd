# scripts/units/spawn_gate.gd
# 出怪口：位置由**场景摆放**（不写死坐标）。每波在这里生成 N 只怪。
# 自己注册到 WaveManager（WaveManager 是 RefCounted，够不着场景树）。
class_name SpawnGate
extends Node2D

const ENEMY_SCENE := "res://scenes/enemies/enemy.tscn"

@export var enemy_data: EnemyData                   # 奇数波用这份
@export var alternate_enemy_data: EnemyData         # 偶数波换这份（留空则一直用上面那份）
# Boss 波（第 10 / 15 / 20 / 25 / 30 波，规则在 WaveManager.is_boss_wave）**额外**生成的 Boss 白板。
# 留空 = 该波不出 Boss（测试场景 / 还没配 Boss 的关卡不会因此报错）。
@export var boss_data: EnemyData
@export var spread: float = 8.0                     # 同波内横向错开，避免完全重叠
# 行军途经点（世界坐标）。**手填兜底**：场景里有 GameMap 且 path_index 有效时优先用折线，
# 这里留空 = 直线。Enemy 只认「一串途经点」，所以两种来源它都无所谓。
@export var waypoints: Array[Vector2] = []
# 走 GameMap 的第几条折线。**关卡作者要摆的就是这个**（单机地图只有第 0 条）。
@export var path_index: int = 0

# 入组 + 把自己注册给 WaveManager。注册必须在这里做：WaveManager 是 RefCounted，
# 拿不到场景树；反过来 SpawnGate 是节点，能拿到 GameManager（Autoload）。
func _ready() -> void:
	add_to_group("spawn_gates")
	if GameManager.wave_manager != null:
		GameManager.wave_manager.bind_gate(self)
	else:
		push_warning("[SpawnGate] GameManager.wave_manager 还没建好，出怪口未注册")

# 生成一波怪，返回**本波生成的怪**列表（含 Boss）—— WaveManager 靠它判清空（天然不含上一波残留）。
# boss = true 且配了 boss_data 时：普通怪照出 + **额外**一只 Boss（DESIGN §四.3「Boss + 普通怪」）。
# 第三参有默认值：旧的 2 参调用（自检里的 spawn_wave(1, 1)）行为完全不变。
# 【批 6.19】**进攻怪修正** ✓（用户 2026-10-24：**永久生效 ✓ 同区相加 ✓** —— 2×+50% + 1×+10% = **+110%** ✓）
#   · `StatType.ENEMY_COUNT`   → 每波**数量** +N ✓
#   · `StatType.ENEMY_STRENGTH` → 每波**属性** ×(1 + Σ百分比) ✓（百分比区天然同区相加 ✓ 不用额外写 ✗）
#   ⚠️ 读的是**本地玩家英雄**的 `stats.get_final(...)` ✓ —— 卡是 SELF/TEAM 作用域 ✓ 走 StatBlock 自然聚合 ✓
#   ⚠️ 必须 `duplicate()` 白板 ✗ —— 直接改 `data` 会污染 .tres 共享对象 ✓（全项目都会变 ✓）
func _wave_mods() -> Dictionary:
	var cnt := 0
	var pct := 0.0
	for h in get_tree().get_nodes_in_group("heroes"):
		if h == null or not is_instance_valid(h):
			continue
		var st = h.get("stats")
		if st == null:
			continue
		cnt = maxi(cnt, int((st as StatBlock).get_final(StatBlock.StatType.ENEMY_COUNT)))
		pct = maxf(pct, float((st as StatBlock).get_final(StatBlock.StatType.ENEMY_STRENGTH)))
	return {"count": cnt, "pct": pct}

func spawn_wave(count: int, wave_index: int, boss: bool = false) -> Array:
	var out: Array = []
	var data: EnemyData = enemy_data
	# 【批 6.19】进攻怪修正 ✓（数量 +N ✓ 强度 ×(1+Σ%) ✓）
	# 【批 6.37】**强度改成绿字** ✗（用户 2026-10-25 指出：不该改白板 ✓）
	#   旧版 `data.duplicate()` + `data.max_hp *= mul` 有**两个**问题 ✗：
	#     ① 改白板 ✓ 违反「白板=静态值」约定 ✓ 破坏同区相加 ✓ `get_final()` 看不到 ✓
	#     ② **偶数波会把它冲掉** ✗ —— 下面 `alternate_enemy_data` 会整个覆盖 `data` ✗
	#   现在：把 pct 传给每只怪 ✓ `Enemy.recalculate_stats()` 里进 `_percent` 桶 ✓
	var mods := _wave_mods()
	count += int(mods["count"])
	var _pct: float = float(mods["pct"])
	if _pct > 0.0:
		print("[SpawnGate] 进攻怪强度 +%.0f%%（绿字 ✓ 只缩放 生命/攻击/防御 ✓）" % (_pct * 100.0))
	# 交替白板：偶数波换一份，让难度有变化。**不是元规则** —— 只是换一份 .tres。
	if alternate_enemy_data != null and wave_index % 2 == 0:
		data = alternate_enemy_data
	if data == null:
		push_warning("[SpawnGate] enemy_data 为空，本波不生成怪")
		return out

	var scene: PackedScene = load(ENEMY_SCENE)
	var container: Node = get_parent()
	var route := _route_points()
	# 【出生就分配好攻击哪个基地】DESIGN §四.2。单机只有一个基地，取场景里第一个建筑；
	# 多玩家时这里改成按玩家分配（每个玩家一个基地）。
	var dest = get_tree().get_first_node_in_group("building")
	for i in range(count):
		var e = scene.instantiate()
		e.enemy_data = data
		if _pct > 0.0:
			e.spawn_bonus_pct = _pct   # 【批 6.37】绿字加成 ✓ 必须在 add_child 之前（_ready 里会 recalculate_stats ✓）
		# 在 add_child 之前绑定：Enemy._ready 里只在 destination 为空时才自动认领
		if dest != null:
			e.bind_destination(dest)
		if not route.is_empty():
			e.set_march_path(route)
		container.add_child(e)
		# 加进树之后再设 global_position：父节点不一定在原点
		e.global_position = global_position + Vector2(float(i) * spread, 0.0)
		out.append(e)
	# Boss：与普通怪同路、同目的地，只是换一份白板 + 出生点错开。
	# **不是替换**：普通怪该出多少还出多少（DESC「Boss + 普通怪」）。
	var spawned_boss := false
	if boss and boss_data != null:
		var b = scene.instantiate()
		b.enemy_data = boss_data
		if dest != null:
			b.bind_destination(dest)
		if not route.is_empty():
			b.set_march_path(route)
		container.add_child(b)
		b.global_position = global_position + Vector2(float(count) * spread, -spread * 2.0)
		out.append(b)
		spawned_boss = true
	print("[SpawnGate] 第 %d 波生成 %d 只（白板 %s%s）"
		% [wave_index, out.size(), data.id, "，含 Boss：" + boss_data.id if spawned_boss else ""])
	return out

# 【路线三级取法】GameMap 的第 path_index 条折线 → 手填 waypoints → 空（直线）。
# **惰性查 GameMap**，不在 _ready 里存引用：出怪口可能比 GameMap 更早 ready，
# 而生成发生在很久之后，那时它一定在树上（用组查，不硬编码节点路径）。
# 兜底是**必须的** —— 不是所有地图 / 测试场景都有 GameMap。
func _route_points() -> Array[Vector2]:
	var map = get_tree().get_first_node_in_group("game_map")
	if map != null:
		var line: PackedVector2Array = map.path_points(path_index)
		if not line.is_empty():
			var from_map: Array[Vector2] = []
			for p in line:
				from_map.append(p)
			return from_map
	return waypoints.duplicate()
