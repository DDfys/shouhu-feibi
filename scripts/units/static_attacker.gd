# scripts/units/static_attacker.gd
# **不移动的炮台行为**：范围内最近的敌人 → 攻击间隔 → Combat.damage → 攻击线 + 闪白。
# 基地（Base）与塔（Tower）共用这一份实现 —— 第九刀从 base.gd 抽出来的，**不是复制粘贴**。
#
# 【为什么不放进 Combat】Combat 是**纯函数**层（伤害 / 间隔 / 闪白三件静态工具，无状态）；
#   本类要持有 _attack_cd 与宿主 / 攻击线的引用，是**有状态的行为对象**（RefCounted，不是节点）。
# 【为什么不做成基类】做成「StaticAttacker extends CharacterBody2D」的话，Base 要改继承链，
#   而 base_data 这个 @export 一旦改名会牵动 base.tscn / main.tscn 的序列化字段
#   （改名 → 基地白板变 null → 开局即毁）。用「持有引用」的组合方式，
#   Base 的对外 API 与字段一个字都不用动。
#
# 【攻击线 / 闪白】只负责画，不含战斗逻辑（见 AttackLine / Combat.flash_hit 的注释）。
class_name StaticAttacker
extends RefCounted

# 与 enemy.gd / hero.gd 的组名口径一致
const ENEMY_GROUP := "enemies"

var host: Node2D = null            # 宿主（基地 / 塔）：取位置用
var attack_line: Node2D = null     # 宿主的 AttackLine 子节点（可为 null）

# 数值由宿主写入：塔在每次 recalculate 之后刷，基地在 _ready 抄一次白板。
var attack_power: float = 0.0
var attack_range: float = 0.0
var attack_interval: float = INF   # INF = 永不攻击（攻速 <= 0，见 Combat.attack_interval）

var _attack_cd: float = 0.0

func _init(p_host: Node2D, p_attack_line: Node2D = null) -> void:
	host = p_host
	attack_line = p_attack_line

# 只推进冷却。**移动单位（兵）用的就是这个口子**：它自己决定打谁、什么时候打，
# 但「攻击间隔」这件事归本类管（_attack_cd 只有这里持有，不在兵里再存一份）。
# 【为什么兵不直接调 tick()】tick() 会自己做一次「射程内最近敌人」的索敌并开打 ——
#   那会让「纯移动」也自动攻击，违反 war3 规矩（想边走边打要用 A + 左键）。
func advance_cooldown(delta: float) -> void:
	_attack_cd -= delta

# 每帧由宿主的 _physics_process 调（这段逻辑不该在宿主里各写一遍）。
# 返回 true 表示**本帧真的打了一下**（调试 / 自检用，不是战斗状态）。
func tick(delta: float) -> bool:
	if host == null or not is_instance_valid(host):
		return false
	advance_cooldown(delta)
	var target := nearest_enemy()
	if target == null:
		return false
	if host.global_position.distance_to(target.global_position) > attack_range:
		return false          # 不移动的炮台：够不着就是够不着
	return try_attack(target)

# 攻击范围内最近的敌人（跳过已死的）。和 enemy.gd / hero.gd 一样走 group + 距离比较，**不用 Area2D**。
func nearest_enemy() -> Node2D:
	if host == null or not is_instance_valid(host):
		return null
	var best: Node2D = null
	var best_d := INF
	for n in host.get_tree().get_nodes_in_group(ENEMY_GROUP):
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		var d: float = host.global_position.distance_to((n as Node2D).global_position)
		if d <= attack_range and d < best_d:
			best_d = d
			best = n
	return best

# 打一下。**冷却在这里扣**：调用方只管「够得着就叫我」。
func try_attack(target) -> bool:
	if _attack_cd > 0.0 or not is_instance_valid(target):
		return false
	if not target.has_method("take_damage"):
		return false
	_attack_cd = attack_interval
	var dv = target.get("defense")
	var target_defense: float = 0.0 if dv == null else float(dv)
	# 【伤害结算层】统一入口 ✓
	DamagePipeline.strike(self, target, attack_power, target_defense, false)
	if attack_line != null and target is Node2D:
		attack_line.flash_to((target as Node2D).global_position)
	Combat.flash_hit(target)
	return true

# 【治疗】与 `try_attack` **对称**：共用同一个 `_attack_cd` ✓（牧师不能一边奶一边打 ✓）
#   走目标的 `heal()` ✓ 而不是 `take_damage()`——受伤要扣血、治疗要**夹上限** ✓ 两条路不能混 ✓
func try_heal(target, heal_power: float) -> bool:
	if _attack_cd > 0.0 or not is_instance_valid(target):
		return false
	if not target.has_method("heal"):
		return false
	_attack_cd = attack_interval
	target.heal(heal_power, host)
	if attack_line != null and target is Node2D:
		attack_line.flash_to((target as Node2D).global_position)
	Combat.flash_heal(target)
	return true
