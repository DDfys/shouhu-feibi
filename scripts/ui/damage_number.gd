# scripts/ui/damage_number.gd
# **飘字伤害数字**（第十五刀批次 D · 表现层）。
#
# 【三条纪律】
#   1. **不掺逻辑**：它只读一个数字、画一个 Label；伤害结算早就完成了 ✓
#      （Z72 会证明：挂不挂贴图 / 有没有数字，判定与数值结果完全一致 ✓）
#   2. **不刷屏**：同屏上限 MAX_ALIVE，超出就收掉最老的一个 ✓
#   3. **无美术资源也能跑**：用主题默认字体 + 描边，不依赖任何贴图 ✓（将来换字体再说 ✓）
class_name DamageNumber
extends Label

const GROUP := "damage_numbers"
const MAX_ALIVE := 30          # 同屏上限（爆发伤害不至于糊满屏）
const RISE := 34.0             # 上浮像素
const LIFE := 0.65             # 存活秒数

static var _hint := 0          # 给新数字一点横向偏移，避免完全重叠

var _life := 0.0
var _start := Vector2.ZERO

# 唯一入口：在**世界坐标**处飘一个数字。`amount` 四舍五入成整数展示。
# `scale_mul`（第十六刀收尾批）：暴击飘字要**更大** ✓ 所以给出一个缩放入参 ✓ 默认 1.0 = 老样子 ✓
#   ⚠️ 只影响这一条飘字自己 ✗ 不碰任何数值、不碰别的飘字 ✓
static func spawn(parent: Node, world_pos: Vector2, amount: float, color := Color(1.0, 0.92, 0.35), scale_mul: float = 1.0) -> DamageNumber:
	if DebugSwitches.disable_damage_numbers:
		return null
	if parent == null or not is_instance_valid(parent) or not parent.is_inside_tree():
		return null
	var alive: Array = parent.get_tree().get_nodes_in_group(GROUP)
	# 【上限要当场生效】`queue_free()` 是**延迟**的，光靠它计数会一直超标（实测飘 40 个后存活 50 ✗）→
	#   先 `remove_from_group()` 把计数立刻降下来，再 queue_free ✓
	while alive.size() >= MAX_ALIVE:
		var oldest = alive[0]                      # get_nodes_in_group 按入树顺序 → 第一个就是最老的 ✓
		alive.remove_at(0)
		if is_instance_valid(oldest):
			oldest.remove_from_group(GROUP)
			oldest.queue_free()
	var n := DamageNumber.new()
	n.text = str(int(round(amount)))
	n.add_theme_color_override("font_color", color)
	n.add_theme_color_override("font_outline_color", Color(0.05, 0.05, 0.05, 0.9))
	n.add_theme_constant_override("outline_size", 4)
	n.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	if scale_mul != 1.0:
		n.scale = Vector2(scale_mul, scale_mul)    # 暴击更大 ✓（只动这一个 Control ✓ 不影响判定 ✓）
		n.add_theme_constant_override("outline_size", 6)
	n.z_index = 90                                 # 盖在单位与圈之上
	n.mouse_filter = Control.MOUSE_FILTER_IGNORE   # 不挡点选 ✓（表现层绝不能吃输入）
	n._start = world_pos + Vector2(float(_hint % 3 - 1) * 7.0, 0.0)
	_hint += 1
	n.position = n._start
	parent.add_child(n)
	return n

func _ready() -> void:
	add_to_group(GROUP)

# 用 `_process` 手动推进（不用 Tween）：headless 下行为一致，也便于自检断言 ✓
func _process(delta: float) -> void:
	_life += delta
	var t: float = clampf(_life / LIFE, 0.0, 1.0)
	position = _start + Vector2(0.0, -RISE * t)
	scale = Vector2.ONE * (0.7 + 0.3 * minf(t * 4.0, 1.0))
	modulate.a = 1.0 - t * t                            # 后段淡出
	if _life >= LIFE:
		queue_free()

func life_ratio() -> float:
	return clampf(_life / LIFE, 0.0, 1.0)
