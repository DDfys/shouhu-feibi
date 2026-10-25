extends SceneTree
func _initialize() -> void:
	# ① 概率边界
	print("[probe] chance(0)=", Rng.chance(0.0), "（期望 false）  chance(1)=", Rng.chance(1.0), "（期望 true）")
	# ② 统计：chance(0.25) 掷 4000 次的命中率
	var hit := 0
	for i in range(4000):
		if Rng.chance(0.25):
			hit += 1
	print("[probe] chance(0.25) 命中率 = ", "%.3f" % (float(hit) / 4000.0), "（期望≈0.250）")
	# ③ 种子确定性：同种子两次序列必须一致
	Rng.set_seed(12345)
	var a: Array = []
	for i in range(8):
		a.append(Rng.randi_range(0, 999))
	Rng.set_seed(12345)
	var b: Array = []
	for i in range(8):
		b.append(Rng.randi_range(0, 999))
	print("[probe] 同种子两次序列一致=", a == b, "  locked=", Rng.is_seed_locked())
	# ④ 洗牌：元素不丢不重 + 确实打乱
	Rng.reseed_local()
	var arr := [1, 2, 3, 4, 5, 6, 7, 8]
	Rng.shuffle(arr)
	var sorted := arr.duplicate()
	sorted.sort()
	print("[probe] 洗牌后=", arr, " 元素完整=", sorted == [1, 2, 3, 4, 5, 6, 7, 8], " 打乱=", arr != [1, 2, 3, 4, 5, 6, 7, 8])
	quit()
