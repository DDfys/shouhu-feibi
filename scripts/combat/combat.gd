# scripts/combat/combat.gd
# 战斗层：**伤害公式、攻击间隔、攻击可视化**的共用入口。
#
# 【这一层不做属性】
#   不接 StatBlock 的 apply / 台账 / unit_context —— 攻击力、防御、攻速、射程
#   都是单位生成时从数据抄一份固定值（英雄读 HeroData，怪物读 EnemyData）。
#   本文件只提供纯函数，英雄与怪物共用同一处实现，避免两边各算一套。
class_name Combat
extends RefCounted

# 攻速上限的**唯一出处**就是 StatBlock.ATTACK_SPEED_CAP。
# 复用 StatBlock.ATTACK_SPEED_CAP，保证上限只有一处定义。
# 只读常量，不接 StatBlock 的其他部分（不走 apply / 不写台账 / 不构造 unit_context）。
static func max_attack_speed() -> float:
	return StatBlock.ATTACK_SPEED_CAP

# 攻击间隔（秒）= 1 / min(攻速, 上限)。
# speed <= 0 → INF，调用方用它表示「永不攻击」：
#   _attack_cd -= delta 里 INF - delta 仍然是 INF，永远不会 <= 0，天然不触发，不需要额外分支。
static func attack_interval(attack_speed: float) -> float:
	if attack_speed <= 0.0:
		return INF
	return 1.0 / minf(attack_speed, max_attack_speed())

# 伤害 = max(1, 攻击力 - 防御力)。防御再高也至少掉 1 点。
# 【注意】「对 Boss +10%」「暴击」「穿甲」这类**条件修正**不在这一处加 ——
# 那属于条件修正器机制（ARCHITECTURE 第十三章），不要往这个公式里塞 if。
static func damage(attack: float, defense: float) -> float:
	return maxf(1.0, attack - defense)

# 【阈值判定不在这里】第十二刀起，「跨过阈值」的唯一实现在 `EffectCondition.crossed()`
#   （触发条件是属性层 / 效果层的事，与伤害公式无关）。本文件只管伤害、攻击间隔、攻击可视化三件事，
#   不要再往这里加第二份阈值逻辑。

# ---------- 攻击可视化（另一半是 AttackLine 的攻击线）----------
# 目标闪一下：变红 + 0.12 秒 tween 回白色。零状态、不用粒子和动画资源。
static func flash_hit(node) -> void:
	_flash(node, Color(1.0, 0.45, 0.45))          # 受击：红

# 【治疗】与 flash_hit 对称：绿一下 ✓ 同样**只负责画** ✓（牧师用 ✓ 第十五刀批 2）
static func flash_heal(node) -> void:
	_flash(node, Color(0.55, 1.0, 0.62))          # 治疗：绿

static func _flash(node, tint: Color) -> void:
	if not (node is CanvasItem):
		return
	node.modulate = tint
	var tw: Tween = node.create_tween()   # node 是弱类型，不能靠 := 推断
	tw.tween_property(node, "modulate", Color.WHITE, 0.12)
