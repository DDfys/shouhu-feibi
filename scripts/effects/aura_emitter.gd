# scripts/effects/aura_emitter.gd
# 光环发射器（第十三刀）：挂在**持有光环的单位**身上，每 0.25 秒把光环效果写进范围内目标的容器。
#
# 【为什么是「共用行为对象」而不是往四个单位各抄一遍】
#   与 StaticAttacker 同款：光环这件事（查询 / 写入 / 离开删除 / 死亡清场）与「是谁在持有」无关，
#   所以抽成一个 RefCounted，英雄 / 怪（将来塔 / 兵）各持一个实例、各写 3 行接线。
#
# 【记录表（用户定稿方案 a）】_affected：光环 uid → { 目标: true }。
#   · 每 tick 比对「这次在范围里」与「上次在范围里」：新进的写 key、离开的删 key；
#   · **持有者死亡 / 移出场景 → 主动清掉所有目标的 aura:* key 并清空记录表**
#     （不主动清的话，持有者死后目标会永远挂着那个 key，属性永久提升 —— Z3 就是测这个）。
#
# 【本刀不做】光环叠加规则（同名光环互相覆盖）、限时光环（= 技能）、光环的施放表现。
class_name AuraEmitter
extends RefCounted

const TICK_INTERVAL := 0.25          # 光环刷新周期（秒）：够快看不出延迟，又远低于每帧
const TARGET_GROUP := "units_all"    # 吃属性层的单位都在这个组（英雄 / 塔 / 兵 / 怪；基地不在，见 aura_data.gd）

var holder: Node2D = null            # 持有者（光环的中心）
var auras: Array[AuraData] = []
var _tick: float = 0.0
var _affected: Dictionary = {}       # 光环 uid(String) -> { 目标节点: true }

# 接线：宿主 + 它的光环清单（来自 UnitData.auras，.tres 上填）
func setup(host: Node2D, list: Array) -> void:
	holder = host
	auras = []
	for a in list:
		if a != null and a is AuraData:
			auras.append(a)

# 持有者的运行时身份：用**节点实例 id**（进程内单调、不复用；活着期间稳定）。
# 与 HeroProgress.instance_id 的区别：光环跟着「这具身体」走（身体没了光环就该消失），所以用节点 id。
func source_uid() -> String:
	return str(holder.get_instance_id()) if holder != null else "0"

# 容器 key：aura:<持有者uid>:<光环id>（用户定稿的格式）
func key_of(a: AuraData) -> String:
	return "aura:%s:%s" % [source_uid(), a.uid()]

# 给范围圈用：每个光环一个半径
func ranges() -> Array:
	var out: Array = []
	for a in auras:
		out.append(a.range)
	return out

# 每帧调用（宿主自己调）。内部按 0.25 秒限流 —— 不每帧扫全场。
func tick(delta: float) -> void:
	if DebugSwitches.disable_aura_tick:   # 护栏开关（默认关，见 debug_switches.gd）
		return
	if holder == null or not is_instance_valid(holder) or auras.is_empty():
		return
	# 持有者死了 → **立刻撤光环**（不等下次 tick 的「自然清」：那期间目标会白吃属性）
	if holder.has_method("is_dead") and holder.is_dead():
		if not _affected.is_empty():
			clear_all()
		return
	_tick += delta
	if _tick < TICK_INTERVAL:
		return
	_tick = 0.0
	_refresh_all()

# 主动清场：把我写过的所有 key 删掉，再清空记录表。**幂等**（重复调用无副作用）。
func clear_all() -> void:
	for k in _affected.keys():
		var uid: String = String(k)
		for t in _affected[k].keys():
			if is_instance_valid(t):
				EffectWriter.remove(t, uid)
	_affected.clear()

func affected_count() -> int:
	var n := 0
	for k in _affected.keys():
		n += _affected[k].size()
	return n

func _refresh_all() -> void:
	var tree := holder.get_tree()
	if tree == null:
		return
	# 一次取组，所有光环共用（不是每个光环查一次）
	var candidates: Array = tree.get_nodes_in_group(TARGET_GROUP)
	for a in auras:
		_apply_one(a, candidates)

func _apply_one(a: AuraData, candidates: Array) -> void:
	var uid: String = key_of(a)
	var now: Dictionary = {}
	for n in candidates:
		if not is_instance_valid(n) or not (n is Node2D):
			continue
		if not a.accepts(n):
			continue
		if (n as Node2D).global_position.distance_to(holder.global_position) > a.range:
			continue
		now[n] = true        # 光环也作用到持有者自己（war3 惯例：虔诚光环连圣骑士自己都加）
	var prev: Dictionary = _affected.get(uid, {})
	for t in now.keys():
		if not prev.has(t):
			EffectWriter.write(t, uid, a.effects)     # 新进范围
	for t in prev.keys():
		if now.has(t):
			continue
		if is_instance_valid(t):
			EffectWriter.remove(t, uid)               # 离开范围（目标已释放就不用删，容器随它没了）
	_affected[uid] = now
