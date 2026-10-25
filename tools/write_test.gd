extends SceneTree
func _init() -> void:
	# ① FileAccess 直写 ✓
	var f = FileAccess.open("res://data/cards/_probe.txt", FileAccess.WRITE)
	print("FileAccess res:// → ", f != null)
	if f != null:
		f.store_string("ok"); f.close()
	# ② ResourceSaver 保存一个空 CardData ✓
	var c := CardData.new()
	c.id = "_probe_card"
	var e1 := ResourceSaver.save(c, "res://data/cards/_probe.tres")
	print("ResourceSaver res:// → err=", e1)
	# ③ 存到 user:// 对照 ✓
	var e2 := ResourceSaver.save(c, "user://_probe.tres")
	print("ResourceSaver user:// → err=", e2)
	quit()