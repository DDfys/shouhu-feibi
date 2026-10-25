# scripts/units/crowd.gd
# 【兵海：位置松弛 + 8 帧错相索敌节流】第十六刀批 4（原 ⑤）
#
# 设计照搬老项目 `systems/crowd.gd`（HANDOFF A.3 有完整参考 ✓），并按 A.4 做了**必要的适配**：
#   · 位置松弛：空间哈希 + **半邻域** + 质量加权 + 允许 18% 重叠 ✓
#     —— 半邻域是为了避免「a 推 b、b 又推 a」= 双倍刚度 → 密集队形来回抽搐 ✓
#   · 索敌节流：**每帧照旧做廉价校验**（is_instance_valid / is_dead / 距离 ✓），
#     **只把「重新搜最近目标」限流到 8 帧一次** ✓ —— 因为 R14（出 leash 一帧内解锁）与 H7（移出组立刻改打建筑）
#     要求**即时反应** ✗，老项目那种「缓存还活着就直接返回」不能照抄 ✓
class_name Crowd
extends RefCounted

const CELL := 64.0        # 空间哈希格子边长
const STIFF := 0.35       # 每帧解算掉多少穿透
const DEAD := 0.82        # 允许 18% 重叠：密集队形静止后不抖
const MAX_PUSH := 6.0     # 每帧最多推开多少像素
const DEFAULT_RADIUS := 16.0   # 单位默认「体积半径」（没有 body_radius 时用它 ✓ 与碰撞圆 14 同量级 ✓）
const ACQ_INTERVAL := 8   # 索敌节流周期（帧）
const HALF_NEIGHBORS := [[1, 0], [-1, 1], [0, 1], [1, 1]]

# 空间哈希（每帧只重建一次：第一个用它的单位建 ✓ 其余复用 ✓）
static var _hash: Dictionary = {}
static var _hash_frame: int = -1
static var _hash_units: Array = []

# 计数（自检用：证明「索敌真的被限流了」✓ 而不是「写了常量没人用」✗）
static var _pending: Dictionary = {}  # 一对单位只解算一次 ✓ 另一方的那半暂存在这（下一帧取 ✓）
static var acq_searches: int = 0     # 真正跑了「重新搜最近目标」的次数
static var acq_checks: int = 0       # 每帧廉价校验的次数

static func reset_counters() -> void:
	acq_searches = 0
	acq_checks = 0

# 错相：按 instance_id % period 把单位分到不同相位 ✓（老项目同款 ✓）
static func stagger_ok(node, period: int = ACQ_INTERVAL) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	return Engine.get_physics_frames() % period == node.get_instance_id() % period

static func radius_of(unit) -> float:
	var r = unit.get("body_radius") if unit != null else null
	return DEFAULT_RADIUS if r == null else float(r)

static func mass_of(unit) -> float:
	var m = unit.get("push_mass") if unit != null else null
	return 1.0 if m == null else float(m)

# 每帧重建一次空间哈希（第一个调用者建 ✓）
static func _ensure_hash(units: Array) -> void:
	var f := Engine.get_physics_frames()
	if _hash_frame == f:
		return
	_hash_frame = f
	_hash.clear()
	_pending.clear()      # 每帧清空：暂存的那半只活一帧 ✓
	_hash_units = units
	for u in units:
		if u == null or not is_instance_valid(u) or not (u is Node2D):
			continue
		var key := _key((u as Node2D).global_position)
		var bucket: Array = _hash.get(key, [])
		bucket.append(u)
		_hash[key] = bucket

static func _key(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / CELL)), int(floor(p.y / CELL)))

# 位置松弛：返回本单位这一帧应该被推开的位移 ✓（**不做落地** ✗ 落地由调用方过 GameMap.is_walkable ✓）
static func push_for(unit, units: Array) -> Vector2:
	if unit == null or not is_instance_valid(unit) or not (unit is Node2D):
		return Vector2.ZERO
	_ensure_hash(units)
	var a := unit as Node2D
	var ra := radius_of(unit)
	var ma := mass_of(unit)
	# ⚠️ 起点是**别人这一帧分给我的那半**（一对只解算一次 ✓ 另一半暂存在 _pending ✓）
	var push: Vector2 = _pending.get(a.get_instance_id(), Vector2.ZERO)
	var cell := _key(a.global_position)
	# ⚠️ **必须包含自己所在格子** ✗ —— 半邻域只扫 4 个**邻格** ✓，
	#   而挤在一起的兵通常**同格** → 不扫自己格子就永远看不见彼此 ✓（首版 Z88 最小间距 = 0 就是这么来的 ✗）
	var cells: Array = [Vector2i.ZERO]
	for off in HALF_NEIGHBORS:
		cells.append(Vector2i(off[0], off[1]))
	for coff in cells:
		var bucket: Array = _hash.get(cell + coff, [])
		for other in bucket:
			if other == unit or not is_instance_valid(other):
				continue
			var b := other as Node2D
			if b == null:
				continue
			var rb := radius_of(other)
			var d: float = a.global_position.distance_to(b.global_position)
			var want: float = (ra + rb) * DEAD
			if d >= want or d <= 0.001:
				continue
			var overlap: float = want - d
			var dir: Vector2 = (a.global_position - b.global_position).normalized()
			var mb := mass_of(other)
			# **一对只解算一次**（半邻域的本意 ✓ 否则「a 推 b、b 又推 a」= 双倍刚度 → 抽搐 ✗）
			if b.get_instance_id() < a.get_instance_id():
				continue
			# 质量加权：位移按质量**反比**分配 ✓（英雄/建筑 push_mass 很大 → 几乎推不动 ✓）
			var w: float = (1.0 / ma) / ((1.0 / ma) + (1.0 / mb))
			var total: Vector2 = dir * overlap * STIFF
			push += total * w * 2.0
			# ⚠️ 给另一方的必须是**反方向** ✗ —— `dir` 是「我离开他」的方向 ✓，他要往相反那边走 ✓。
			#   首版这里用了同一个 dir → 两个兵**同向**平移、间距永远不变 ✓（Z88 用诊断打印抓到的 ✓）
			_pending[b.get_instance_id()] = _pending.get(b.get_instance_id(), Vector2.ZERO) + (-dir) * overlap * STIFF * (1.0 - w) * 2.0
	if push.length() > MAX_PUSH:
		push = push.normalized() * MAX_PUSH
	return push
