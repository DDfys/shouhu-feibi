extends SceneTree
const S = preload("res://scripts/stats/stat_block.gd")

func _mk_effect(stat: int, pct: float) -> Resource:
	var e = load("res://scripts/cards/stat_modifier_effect.gd").new()
	e.stat_type = stat
	e.value_type = 1
	e.value = pct
	e.pool = 0
	e.target_type = 0
	return e

func _bench(label: String, n_sources: int, inner: int) -> void:
	var sb = S.new()
	var base := {}
	for st in [0,1,2,3,4,5,6,7,8,9,10,11,14,15,16,17]:
		base[st] = 100.0
	var ctx := S.make_context(base, 0, 0, "bench", 0)
	for i in range(n_sources):
		var effs: Array = []
		for k in range(3):
			effs.append(_mk_effect(9 + (i + k) % 3, 10.0 + i))
		S.apply_all(sb, effs, "card_%d" % i, ctx)
	# 预热
	for i in range(50):
		sb.recalculate(base, 0)
	var t0 := Time.get_ticks_usec()
	for i in range(inner):
		sb.recalculate(base, 0)
	var t1 := Time.get_ticks_usec()
	print("[bench] ", label, "（来源=", n_sources, " ×", inner, " 次）→ 单次 ", "%.2f" % (float(t1 - t0) / float(inner)), " 微秒")

func _initialize() -> void:
	_bench("13 张卡", 13, 5000)
	_bench("40 张卡", 40, 5000)
	_bench("100 张卡", 100, 2000)
	_bench("300 张卡", 300, 1000)
	quit()
