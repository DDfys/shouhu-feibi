# scripts/effects/periodic_action_instance.gd
# **持续行为实例**基类（第十四刀批 2A）：一个真正的节点，有逻辑、有 `_draw` 视觉。
#
# 【为什么是节点而不是「无实体数据」】持续行为要「看得见 + 每周期判定 + 有生命周期」：
#   做成节点就三样都白拿（进场景树、`_physics_process`、`_draw`），也方便自检直接摆位置断言。
# 【它是行为类效果的下游】`ActionEffect.execute()` 负责**生成**它，它负责**每周期再执行**效果：
#   每周期调用的仍是 `ActionRunner.run_all()` —— 执行入口始终只有一个。
# 【生命周期三种结束方式】① `duration` 到 ② 子类自己的条件（投射物到射程尽头）③ 手动 `queue_free()`。
# 【数量上限】`can_spawn()` 用**组计数**判（不引入静态计数器：静态计数与 queue_free 的延迟释放会不同步）。
class_name PeriodicActionInstance
extends Node2D

const GROUP := "periodic_actions"
const MAX_ALIVE := 200        # 全局上限（用户拍板：超出就**拒绝生成新的并打日志**，不杀最老的）

var tick_interval := 0.5      # 周期（秒）
var duration := 4.0           # 生命周期（<= 0 = 不限时，由子类条件收尾）
var effects: Array = []       # 每周期执行的行为类效果
var caster = null             # 只用于 ctx（施法者死后实例照样跑完 —— 投射物明确要求这条）

var _acc := 0.0
var _life := 0.0
var _ctx: Dictionary = {}

# 场上还活着几个（自检与上限共用）
static func alive_count(tree: SceneTree) -> int:
	return 0 if tree == null else tree.get_nodes_in_group(GROUP).size()

static func can_spawn(tree: SceneTree, limit: int = MAX_ALIVE) -> bool:
	if DebugSwitches.disable_periodic_actions:   # 护栏开关（默认关）
		return false
	return alive_count(tree) < limit

func setup(caster_node, interval: float, dur: float, effs: Array, ctx: Dictionary = {}) -> void:
	caster = caster_node
	tick_interval = maxf(0.02, interval)
	duration = dur
	effects = effs
	_ctx = ctx.duplicate()

func _ready() -> void:
	add_to_group(GROUP)
	_on_spawned()
	_tick()                       # **生成即结算一次**：否则 0.5 秒的周期会让「落点当场生效」变成干等

func _physics_process(delta: float) -> void:
	_life += delta
	if duration > 0.0 and _life >= duration:
		_expire()
		return
	_acc += delta
	while _acc >= tick_interval:
		_acc -= tick_interval
		_tick()
	queue_redraw()

# 每周期：查目标 → 执行效果。目标为空就跳过（不产生任何写入）
func _tick() -> void:
	var targets := _query()
	if targets.is_empty():
		return
	ActionRunner.run_all(effects, tick_ctx(targets))

# 每周期 tick 用的上下文：继承施放时的 ctx（含 mode / aim_*），换掉 targets 与 caster
# 【caster 死了就置空】行为效果自己会判 is_instance_valid —— 投射物明确要求「施法者死后仍生效」，
#   所以这里不能直接丢弃实例，只是不给它一个悬空引用。
func tick_ctx(targets: Array) -> Dictionary:
	var d := _ctx.duplicate()
	d["targets"] = targets
	d["caster"] = caster if (caster != null and is_instance_valid(caster)) else null
	d["tick"] = true
	return d

func _expire() -> void:
	queue_free()

# 子类覆写：本周期的目标集合（各查各的：AOE 查圆、方向查线段带、投射物自己处理）
func _query() -> Array:
	return []

# 子类覆写：各自的视觉
func _draw() -> void:
	pass

func _on_spawned() -> void:
	pass
