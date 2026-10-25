# scripts/core/rng.gd
# 【批次 34-E】全局随机数**唯一出口** ✓ —— 为联机预留 ✓
#
# 为什么要有它（联机前提）：
#   原来 4 处随机（暴击 / 闪避 / 抽卡 / 敌人词缀）各自调 `randf()` / `Array.shuffle()` ✓
#   单机没问题 ✓；**联机时两端各掷一次 = 世界立刻分家** ✗
#   → 集中到这里后，联机只需 **Host 掷骰结果广播** 或 **Host 广播种子**（ARCHITECTURE 第七节 ✓）
#     都只改**这一个文件** ✓ 不用去追各个调用点 ✓
#
# ⚠️ **不能加第 4 个 Autoload** ✗ —— 项目硬约束是 EventBus / GameManager / NetworkBridge 三个 ✓
#   所以用 class_name + 静态成员 ✓（不需要进场景树 ✓）
#
# 单机行为 ✓：用自己的 RandomNumberGenerator（自动 randomize ✓）→ 与之前的随机等价 ✓
class_name Rng
extends RefCounted

static var _rng: RandomNumberGenerator = null
static var _seed_locked := false

static func _gen() -> RandomNumberGenerator:
	if _rng == null:
		_rng = RandomNumberGenerator.new()
		_rng.randomize()
	return _rng

# 联机用：Host 广播种子 → 各端 set_seed ✓ 之后所有随机结果一致 ✓（单机不要调 ✓）
static func set_seed(s: int) -> void:
	_gen().seed = s
	_seed_locked = true

static func is_seed_locked() -> bool:
	return _seed_locked

# 重置为本地随机（单机默认状态 ✓ 自检用 ✓）
static func reseed_local() -> void:
	_gen().randomize()
	_seed_locked = false

# 0~1 浮点
static func randf() -> float:
	return _gen().randf()

# 概率判定 ✓ p ∈ [0,1]（暴击 / 闪避 / 一切「有 X% 概率」统一走这里 ✓）
static func chance(p: float) -> bool:
	if p <= 0.0:
		return false
	if p >= 1.0:
		return true
	return _gen().randf() < p

static func randf_range(a: float, b: float) -> float:
	return _gen().randf_range(a, b)

static func randi_range(a: int, b: int) -> int:
	return _gen().randi_range(a, b)

# 就地洗牌（替代 Array.shuffle() ✓ Fisher-Yates ✓）
static func shuffle(arr: Array) -> void:
	for i in range(arr.size() - 1, 0, -1):
		var j := _gen().randi_range(0, i)
		var tmp = arr[i]
		arr[i] = arr[j]
		arr[j] = tmp

# 随机取一个（空数组返回 null ✓）
static func pick(arr: Array) -> Variant:
	if arr.is_empty():
		return null
	return arr[_gen().randi_range(0, arr.size() - 1)]
