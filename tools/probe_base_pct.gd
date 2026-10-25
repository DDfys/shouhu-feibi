extends SceneTree
const S = preload("res://scripts/stats/stat_block.gd")
func _mk(stat: int, pct: float, to_base: bool) -> Resource:
	var e = load("res://scripts/cards/stat_modifier_effect.gd").new()
	e.stat_type = stat
	e.value_type = 1
	e.value = pct
	e.pool = 0
	e.apply_to_base = to_base
	return e

func _run(label: String, effects: Array) -> void:
	var base := {0:0.0,1:0.0,2:0.0,3:0.0,4:0.0,5:0.0,6:0.0,7:0.0,8:0.0,9:100.0,10:100.0,11:100.0,14:0.0,15:0.0,16:0.0,17:0.0,18:0.0,19:0.0,20:0.0}
	var sb = S.new()
	var ctx := S.make_context(base, 0, 0, "probe", 0)
	for e in effects:
		S.apply_all(sb, [e], "card_x", ctx)
	sb.recalculate(base, 0)
	print("[probe] ", label, " → 白字力=", "%.1f" % sb.get_base(S.StatType.STR), " 绿字力=", "%.1f" % sb.get_bonus(S.StatType.STR), " 最终力=", "%.1f" % sb.get_final(S.StatType.STR))

func _initialize() -> void:
	_run("基础全属性+50%（白字百分比 ✓ 期望 白150/绿0/总150）", [_mk(S.StatType.ALL_STATS, 50.0, true)])
	_run("全属性+50%（绿字百分比 ✓ 期望 白100/绿50/总150）", [_mk(S.StatType.ALL_STATS, 50.0, false)])
	_run("两者各一条（期望 白150/绿75/总225 ✓）", [_mk(S.StatType.ALL_STATS, 50.0, true), _mk(S.StatType.ALL_STATS, 50.0, false)])
	_run("两条白字% = 相加（期望 白200 ✓ 100×2.0）", [_mk(S.StatType.ALL_STATS, 50.0, true), _mk(S.StatType.ALL_STATS, 50.0, true)])
	quit()
