# scripts/effects/action_runner.gd
# 行为类效果的**唯一执行入口**（第十四刀）。
#
# 【为什么不把分派写在 SkillBook.cast_slot 里】那样每加一种行为效果就要回去改 cast_slot 的 if-else，
#   而行为效果的种类会一直长（伤害 / 召唤 / 投射物 / 变身 / 击退 / 传送…）。
#   这里只做「遍历 + 调多态 execute()」，**新效果 = 新子类 + 实现 execute()**，本文件永不改。
#
# 【上下文（ctx）由调用方构造，行为效果只读】：
#   { caster: Node2D, skill: SkillData, level: int, power: float, targets: Array }
#   其中 `targets` **直接复用技能那一次目标查询的结果** —— 属性类与行为类共用同一批目标，
#   不另查一次、也不引入第二套 targeting 规则。
class_name ActionRunner
extends RefCounted

# 按数组顺序依次执行；返回每条的结果数组（与 actions 一一对应，便于自检逐条断言）。
# 非 ActionEffect 的项**静默跳过** —— 与 StatBlock 对陌生 effect 的态度一致（不认识就不处理，不炸）。
static func run_all(actions: Array, ctx: Dictionary) -> Array:
	var out: Array = []
	if DebugSwitches.disable_action_effects:   # 护栏开关（默认关，见 debug_switches.gd）
		return out
	for a in actions:
		if a == null or not (a is ActionEffect):
			continue
		out.append(a.execute(ctx))
	return out

# ---------- 【解耦 · 2026-10-25】效果结算的**归属玩家解析**唯一入口 ----------
# 效果不要再直连 GameManager.get_local_player() / players[0] ✗ —— 多人会结算到错误玩家 ✗。
# 优先级：ctx 显式 owner_peer_id → caster 的归属（unit_owner_id() / hero_progress / owner 字段）→ 本地玩家兜底。
# 单机下恒解析为本地玩家 ✓（行为零变化 ✓）。
static func owner_peer_of(ctx: Dictionary) -> int:
	if ctx != null:
		var explicit = ctx.get("owner_peer_id")
		if explicit != null and int(explicit) >= 0:
			return int(explicit)
		var caster = ctx.get("caster")
		if caster != null and is_instance_valid(caster):
			# ⚠️ 只有解析出**合法归属（>= 0）才用** ✓ —— 怪（unit_owner_id() = -1）与哑节点
			#   都退回本地玩家兜底 ✓（与旧行为一致 ✓ 否则效果结算直接 no_player ✗）
			if caster.has_method("unit_owner_id"):
				var uo: int = int(caster.unit_owner_id())
				if uo >= 0:
					return uo
			var hp = caster.get("hero_progress")
			if hp != null and "owner_peer_id" in hp:
				var hpp: int = int(hp.owner_peer_id)
				if hpp >= 0:
					return hpp
			for f in ["owner_peer_id", "peer_id"]:
				var v = caster.get(f)
				if v != null and int(v) >= 0:
					return int(v)
	return GameManager.LOCAL_PEER_ID

static func player_of(ctx: Dictionary):
	return GameManager.players.get(owner_peer_of(ctx))
