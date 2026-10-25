# scenes/main.gd
extends Node

# ---------- 调试入口（战斗层第一 / 二刀）----------
# 生成参数全部 @export，坐标不写死，可在检查器里改。
@export var debug_enemy_data: EnemyData                     # 生成怪用哪份白板
@export var debug_spawn_origin: Vector2 = Vector2(-300, 0)   # 怪的起始位置
@export var debug_hero_data: HeroData                        # F3 生成英雄用哪份白板
# 开局是否自动进入波次准备倒计时。自检实例化 main.tscn 时会把它设成 false ——
# 否则自检跑着跑着会自己出怪，污染其它断言。
@export var auto_start_waves: bool = true

const DEBUG_SPAWN_ONE_KEY := KEY_F1        # F1：生成 1 只怪
const DEBUG_SPAWN_BATCH_KEY := KEY_F2      # F2：生成 50 只怪
const DEBUG_SPAWN_HERO_KEY := KEY_F3       # F3：生成 1 只英雄
# 【批 6.7】新增两个调试键 ✓（用户 2026-10-24：要能看见碰撞体积 + 要调试键 ✓）
const DEBUG_KILL_ALL_KEY := KEY_F4         # F4：**清空所有我方单位**（测回合失败 ✓ 不用手动杀 ✓）
const DEBUG_OVERLAY_KEY := KEY_F6          # F6：**显示/隐藏碰撞体积**（矢量圆 ✓）
const DEBUG_SPAWN_BATCH_COUNT := 50

const ENEMY_SCENE := "res://scenes/enemies/enemy.tscn"
const HERO_SCENE := "res://scenes/units/hero.tscn"
const DEFAULT_ENEMY_DATA := "res://data/enemies/test_slow.tres"
const DEFAULT_HERO_DATA := "res://data/units/test_hero_slow.tres"

@onready var world: Node2D = $World

func _ready() -> void:
	_setup_debug_input()
	if debug_enemy_data == null:
		debug_enemy_data = load(DEFAULT_ENEMY_DATA)
	if debug_hero_data == null:
		debug_hero_data = load(DEFAULT_HERO_DATA)

	# ---- 原有：抽卡与天赋格冒烟 ----
	print("----- 游戏启动，开始测试抽卡与天赋格 -----")
	var pool = CardPool.new()
	var talent_slot = TalentSlot.new()
	var drawn_cards = pool.draw_five()
	print("----- 尝试将抽出的卡放入天赋格 -----")
	for card in drawn_cards:
		talent_slot.add_card(card)
	print("----- 测试完毕，最终状态：", talent_slot.get_talent_status())
	print("[调试] F1=生成1只怪 F2=生成%d只 F3=生成1只英雄 F4=**清空我方** F6=**显示碰撞体积**" % DEBUG_SPAWN_BATCH_COUNT)
	print("[调试] InputMap: %s" % _debug_actions_summary())
	# 分组计数：验收 1/2 靠它确认主场景里的英雄真的入组了，不靠猜
	# 开局进入波次准备倒计时（子节点的 _ready 已经跑完，出怪口已注册）
	if auto_start_waves and GameManager.wave_manager != null:
		GameManager.wave_manager.begin_prep()

	print("[调试] 分组计数 heroes=%d selectable=%d unit=%d building=%d" % [
		get_tree().get_nodes_in_group("heroes").size(),
		get_tree().get_nodes_in_group("selectable").size(),
		get_tree().get_nodes_in_group("unit").size(),
		get_tree().get_nodes_in_group("building").size(),
	])

# 运行时注册 InputMap action —— 避免手写 project.godot 的 [input] 序列化格式。
# 先 has_action 判重，防止重复添加（场景重载 / 再次调用）。
func _setup_debug_input() -> void:
	_ensure_action("debug_spawn_enemy", DEBUG_SPAWN_ONE_KEY)
	_ensure_action("debug_spawn_enemy_batch", DEBUG_SPAWN_BATCH_KEY)
	_ensure_action("debug_spawn_hero", DEBUG_SPAWN_HERO_KEY)
	_ensure_action("debug_kill_friendly", DEBUG_KILL_ALL_KEY)
	_ensure_action("debug_toggle_overlay", DEBUG_OVERLAY_KEY)

func _ensure_action(action: String, key: int) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var ev := InputEventKey.new()
	ev.physical_keycode = key
	InputMap.action_add_event(action, ev)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("debug_spawn_enemy"):
		spawn_enemies(1)
	elif event.is_action_pressed("debug_spawn_enemy_batch"):
		spawn_enemies(DEBUG_SPAWN_BATCH_COUNT)
	elif event.is_action_pressed("debug_spawn_hero"):
		spawn_hero()
	elif event.is_action_pressed("debug_kill_friendly"):
		kill_all_friendly()
	elif event.is_action_pressed("debug_toggle_overlay"):
		toggle_collision_overlay()

# 【批 6.7】F4：清空我方（英雄/兵/塔 —— **基地是无敌的 ✓ 不受影响 ✓**）
#   用途 ✓：不用手动杀光就能测「我方全灭 → 回合失败」✓
func kill_all_friendly() -> void:
	var n := 0
	for grp in ["heroes", "soldiers", "building"]:
		for u in get_tree().get_nodes_in_group(grp):
			if u == null or not is_instance_valid(u) or not u.has_method("take_damage"):
				continue
			# ⚠️ 不能 `bool(u.get(...))` ✗ —— 没有该属性的单位返回 null ✓ `bool(null)` 会**崩** ✗（已踩两次 ✓）
			var inv = u.get("invincible")
			if inv != null and bool(inv):
				continue   # 无敌基地跳过 ✓
			u.take_damage(1.0e12)
			n += 1
	print("[调试] F4 清空我方：", n, " 个单位 ✓（基地无敌保留 ✓）")

# 【批 6.7】F6：碰撞体积显示开关 ✓（矢量圆 ✓ 用户要求 ✓）
var _overlay: Node2D = null

func toggle_collision_overlay() -> void:
	if _overlay == null or not is_instance_valid(_overlay):
		_overlay = load("res://scenes/debug_overlay.gd").new()
		_overlay.z_index = 100   # 画在最上层 ✓
		add_child(_overlay)
	_overlay.visible = not _overlay.visible
	print("[调试] F6 碰撞体积显示 = ", _overlay.visible, " ✓（青=英雄 绿=兵 黄=塔/基地 红=怪）")

# 生成怪。第二刀起怪物自己去找最近的英雄，所以**不再有目标点参数**。
func spawn_enemies(count: int) -> void:
	if debug_enemy_data == null:
		push_warning("[调试] debug_enemy_data 为空，无法生成")
		return
	var scene: PackedScene = load(ENEMY_SCENE)
	for i in range(count):
		# 刻意不写静态类型：Enemy / Hero 是新增的 class_name，
		# 本项目的全局类缓存要等编辑器扫描（--import）后才会收录，写类型会让脚本编译不过。
		var e = scene.instantiate()
		e.enemy_data = debug_enemy_data
		# 多只时轻微错开，避免完全重叠
		e.position = debug_spawn_origin + Vector2(float(i) * 6.0, 0.0)
		world.add_child(e)
	print("[调试] 生成 %d 只怪，当前场上 %d 只" % [count, _enemy_count()])

func spawn_hero() -> void:
	var scene: PackedScene = load(HERO_SCENE)
	var h = scene.instantiate()
	h.hero_data = debug_hero_data
	# 往下排开，避免和主场景里预置的两只英雄重叠
	h.position = Vector2(0.0, 200.0 + 60.0 * float(get_tree().get_nodes_in_group("heroes").size()))
	world.add_child(h)
	print("[调试] 生成英雄 1 只，当前场上英雄 %d 只" % get_tree().get_nodes_in_group("heroes").size())

func _enemy_count() -> int:
	var n := 0
	for c in world.get_children():
		if c is CharacterBody2D and c.has_method("nearest_hero"):
			n += 1
	return n

# 调试显示：把运行时注册的 action 和它实际绑到的键打出来，验收靠它，不靠猜
func _debug_actions_summary() -> String:
	var parts: Array = []
	for a in ["debug_spawn_enemy", "debug_spawn_enemy_batch", "debug_spawn_hero"]:
		var key_names := ""
		for ev in InputMap.action_get_events(a):
			if ev is InputEventKey:
				if key_names != "":
					key_names += "/"
				key_names += OS.get_keycode_string(ev.physical_keycode)
		parts.append("%s=%s" % [a, key_names])
	var s := ""
	for p in parts:
		if s != "":
			s += "  "
		s += str(p)
	return s
