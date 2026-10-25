# scripts/effects/effect_writer.gd
# 效果容器（active_effects）的**唯一写入方**（第十三刀）。
#
# 【为什么单独一个类，而不是基类方法 / StatBlock 静态方法】
#   · 没有基类可放：英雄 / 塔 / 兵 / 怪各自 extends CharacterBody2D，没有共同基类；
#   · 不能塞进 StatBlock：它是**计算器**（三池 / 力敏智换算），而写入容器是「运行时状态管理」，
#     塞进去会让计算器多一个职责（ARCHITECTURE §十七 第 3 条）；
#   · static 纯函数还能被自检直接单测（Z6）。
#
# 【三个写入方共用它】条件效果（ConditionalEffect）、光环（AuraEmitter）、技能（SkillBook，批 2）。
# 新增效果来源 = 新的写入方 = 调这里，**不改容器、不改重算路径**。
class_name EffectWriter
extends RefCounted

# 写入：把 effects 挂到 target 的容器上（同一个 uid 覆盖旧的），并让目标立刻重算。
# effects 是**共享只读**的（.tres 里那份数组直接进容器，没人会改它）。
# 返回是否真的写进去了（目标不吃属性层 → false，调用方据此决定要不要记录）。
static func write(target, uid: String, effects: Array) -> bool:
	var box = _box_of(target)
	if box == null or uid == "" or effects == null or effects.is_empty():
		return false
	box[uid] = effects
	recompute(target)
	return true

# 删除：把该 uid 从容器里摘掉，并让目标立刻重算。返回容器里原本有没有它。
# ⚠️ **必须重算**：不重算的话属性会停留在「带光环」的旧值（战斗层读数来自上次重算的拷贝）。
static func remove(target, uid: String) -> bool:
	var box = _box_of(target)
	if box == null or not box.has(uid):
		return false
	box.erase(uid)
	recompute(target)
	return true

static func has(target, uid: String) -> bool:
	var box = _box_of(target)
	return box != null and box.has(uid)

static func keys_of(target) -> Array:
	var box = _box_of(target)
	return [] if box == null else box.keys()

# 让目标按自己的路径重算（四条消费者路径的入口名统一是 recalculate_stats()）。
# 走 has_method 而不是类型判断：写入方不需要认识单位类型（这正是「效果与单位解耦」）。
static func recompute(target) -> void:
	if target != null and is_instance_valid(target) and target.has_method("recalculate_stats"):
		target.recalculate_stats()

# 目标身上那个容器；没有（例如基地）→ null。
# 不用 in 运算判断属性：get() 的语义更稳（属性不存在就是 null）。
static func _box_of(target):
	if target == null or not is_instance_valid(target):
		return null
	var box = target.get("active_effects")
	if box == null or not (box is Dictionary):
		return null
	return box
