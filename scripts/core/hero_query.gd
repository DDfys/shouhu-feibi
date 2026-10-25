# scripts/core/hero_query.gd
# 【解耦 · 2026-10-25 蓝图B 第三刀】**英雄聚合查询域** —— 从 game_manager.gd 拆出 ✓
#   「扫 heroes 组」的取数全部收口在这里（原来 game_manager 里 3 个函数各扫一遍 ✗）：
#   player_stat / player_luck / distribute_exp。纯静态、无状态 ✓
#   组扫描的隐式依赖（组名 heroes + 节点属性 hero_progress/stats）从 GameManager 收敛到这一个文件 ✓
class_name HeroQuery
extends RefCounted

# 击杀经验的分享半径：怪死时，**以死亡位置为圆心、这个半径内的所有英雄各自获得全额**（不平分）。
# 半径内没有英雄 → 经验丢弃；基地不是英雄，不参与。
# 【为什么现在抽出来了】（原放 game_manager 时的自注：只有一个战斗常量时不提前抽象 ✓）
#   —— 蓝图B 第三刀把三个英雄查询一起搬进来后，这里就是「英雄查询域」的本体 ✓
const EXP_SHARE_RADIUS := 1200.0

# 读某玩家所有英雄里某属性的**最大值**。
# ⚠️ 为什么取 max 不是 sum ✗：卡挂在**玩家**（TalentSlot）上 ✓ 每个英雄看到的都是同一份 ✓
#   → sum 会按英雄数翻倍 ✗
static func player_stat(peer_id: int, stat: int) -> float:
	var best := 0.0
	for h in GameManager.get_tree().get_nodes_in_group("heroes"):
		if h == null or not is_instance_valid(h):
			continue
		if h.get("hero_progress") == null:
			continue
		if int(h.hero_progress.owner_peer_id) != peer_id:
			continue
		var st = h.get("stats")
		if st == null:
			continue
		best = maxf(best, float((st as StatBlock).get_final(stat)))
	return best

# 某玩家第一个有 luck() 的英雄的幸运值（【批 34-M】影响 5 选 1 里 SP/EX 出现率 ✓）
static func player_luck(peer_id: int) -> float:
	for h in GameManager.get_tree().get_nodes_in_group("heroes"):
		if h != null and is_instance_valid(h) and h.has_method("luck"):
			var pid_h: int = 0 if h.get("hero_progress") == null else h.hero_progress.owner_peer_id
			if pid_h == peer_id:
				return float(h.luck())
	return 0.0

# 经验分发：以 center 为圆心、EXP_SHARE_RADIUS 为半径，**范围内每个英雄各得全额**（不平分）。
# 半径内没有英雄 → 丢弃（不兜底给本地玩家）。基地不是英雄，不拿经验。
# 走 Hero.add_exp() —— 它会重算属性并广播 hero_exp_changed / hero_leveled_up。
static func distribute_exp(amount: int, center: Vector2) -> void:
	if amount <= 0:
		return
	for h in GameManager.get_tree().get_nodes_in_group("heroes"):
		if not (h is Node2D) or not is_instance_valid(h):
			continue
		if (h as Node2D).global_position.distance_to(center) > EXP_SHARE_RADIUS:
			continue
		if h.has_method("add_exp"):
			# 【批 34】「经验获取」属性（天赋包）✓ 池内存小数（0.6 = +60%）✓ 没有 stats 时按 1.0 ✓
			var exp_mult := 1.0
			var st = h.get("stats")
			if st != null and st is StatBlock:
				exp_mult = 1.0 + float((st as StatBlock).get_final(StatBlock.StatType.EXP_GAIN))
			h.add_exp(int(round(float(amount) * exp_mult)))
