# tools/bench_units.gd
# 【基准 + 拆解】测 100 / 400 单位 ✓ 并**拆开**物理/AI/节点开销 ✓
extends Node

const MAIN := preload("res://scenes/main.tscn")
const ENEMY := preload("res://scenes/enemies/enemy.tscn")
const SLOW := preload("res://data/enemies/test_slow.tres")
const HERO := preload("res://scenes/units/hero.tscn")
const HERO_DATA := preload("res://data/units/test_hero_full.tres")

var _main: Node = null
var _center := Vector2.ZERO
var _enemies: Array = []

func _ready() -> void:
	_main = MAIN.instantiate()
	add_child(_main)
	await get_tree().process_frame
	await get_tree().physics_frame
	var h = HERO.instantiate()
	h.hero_data = HERO_DATA
	_main.add_child(h)
	h.global_position = Vector2(1600, 1600)
	h.current_hp = 1.0e12
	_center = Vector2(1600, 1600)
	await get_tree().physics_frame
	print("BENCH 基线(0 怪): ", await _measure(120))
	await _spawn(400)
	print("BENCH 400 单位【全开】: ", await _measure(150))
	# 关 AI：不跑 _physics_process → 怪不动 ✓ 但**物理体还在** ✓
	_set_physics(false)
	print("BENCH 400 单位【关 AI ✓ 物理体还在】: ", await _measure(150))
	# 关物理体：把怪从物理空间里摘掉 ✓（collision_layer/mask = 0 + 不再 move_and_slide）
	_set_physics(true)
	_set_collision(false)
	print("BENCH 400 单位【AI 开 ✓ 碰撞关】: ", await _measure(150))
	_set_collision(true)
	print("BENCH 监视器: 节点数=", Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		" 物理体=", Performance.get_monitor(Performance.PHYSICS_2D_ACTIVE_OBJECTS),
		" 碰撞对=", Performance.get_monitor(Performance.PHYSICS_2D_COLLISION_PAIRS))
	get_tree().quit()

func _spawn(n: int) -> void:
	for i in range(n):
		var e = ENEMY.instantiate()
		e.enemy_data = SLOW
		_main.add_child(e)
		var ang := float(i) / float(maxi(n, 1)) * TAU * 4.0
		e.global_position = _center + Vector2(cos(ang), sin(ang)) * 900.0
		_enemies.append(e)
		if i % 40 == 0:
			await get_tree().physics_frame

func _set_physics(on: bool) -> void:
	for e in _enemies:
		if is_instance_valid(e):
			e.set_physics_process(on)

func _set_collision(on: bool) -> void:
	for e in _enemies:
		if is_instance_valid(e):
			e.collision_layer = 4 if on else 0
			e.collision_mask = 1 | 2 if on else 0

func _measure(frames: int) -> String:
	await get_tree().physics_frame
	var total := 0.0
	for i in range(frames):
		await get_tree().physics_frame
		total += float(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0
	return "avg=%.2f ms" % (total / float(frames))