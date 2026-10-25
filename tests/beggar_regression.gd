extends Node

# godot --headless --path . res://tests/selfcheck_scene.tscn -- --selfcheck res://tests/beggar_regression.gd
const Importer = preload("res://tools/talent_importer.gd")
const BEGGAR_PATH := "res://data/cards/card2.tres"

var failures: Array[String] = []
var checks: int = 0

func _ready() -> void:
	_run.call_deferred()

func _check(label: String, passed: bool) -> void:
	checks += 1
	if not passed:
		failures.append(label)
	print("[Beggar] ", "PASS " if passed else "FAIL ", label)

func _books(slot: TalentSlot) -> Array[CardData]:
	var result: Array[CardData] = []
	for card in slot.cards:
		if card.tags.has("武功秘籍"):
			result.append(card)
	return result

func _run() -> void:
	CardPool.unlock_all_for_tests = false
	var beggar: CardData = load(BEGGAR_PATH)
	var grant: GrantCardEffect = beggar.actions[0] as GrantCardEffect
	_check("真实旧书摊只有一个给卡动作，数量为一本", beggar.actions.size() == 1 and grant != null and grant.count == 1)
	_check("真实旧书摊按武功秘籍词条筛选，允许普通及绝世", grant.tag_filter == "武功秘籍" and grant.name_filter == "")
	var normal: CardData = load("res://data/cards/card10.tres")
	var rare: CardData = load("res://data/cards/card14.tres")
	_check("候选同时包含王八拳和浩然正气歌（绝世）", grant._passes(normal) and grant._passes(rare))

	# 用实际效果原文走整表导入，避免重新导入后又把概率说明当成硬性筛选。
	var effect_text: String = grant.description
	var imported: Dictionary = Importer.parse_talent_table("id,名称,稀有度,效果,解锁条件\nregbeggar,旧书摊,R,\"%s\",开局解锁" % effect_text)
	var parsed: CardData = imported["cards"][0]
	_check("整句导入只生成一个随机秘籍动作", parsed.actions.size() == 1 and parsed.actions[0] is GrantCardEffect)
	var parsed_grant: GrantCardEffect = parsed.actions[0]
	_check("有概率获得绝世不限制为必出绝世", parsed_grant.count == 1 and parsed_grant.tag_filter == "武功秘籍" and parsed_grant.name_filter == "")
	var guaranteed: Dictionary = Importer.parse_grant_token("额外获得两本武功，且必然是绝世武功")
	_check("必然绝世仍按两本绝世解析", guaranteed["ok"] and guaranteed["res"].count == 2 and guaranteed["res"].name_filter == "绝世")
	var explicit_rare: Dictionary = Importer.parse_grant_token("随机获得一本绝世武功")
	_check("直接指定绝世仍保留名字筛选", explicit_rare["ok"] and explicit_rare["res"].name_filter == "绝世")

	# 真实主场景包含 HeroA/HeroB；从抽卡按钮回调走完整的给卡、重算、UI 信号链。
	var main = load("res://scenes/main.tscn").instantiate()
	main.auto_start_waves = false
	add_child(main)
	await get_tree().process_frame
	var panel = main.get_node("UILayer/DrawPanel")
	var hero_a = main.get_node("World/HeroA")
	var hero_b = main.get_node("World/HeroB")
	var local: PlayerData = GameManager.get_local_player()
	panel._show_candidates([beggar])
	panel._set_state(panel.DrawState.CHOOSING)
	panel.card_container.get_child(0).pressed.emit()
	var books: Array[CardData] = _books(local.talent_slot)
	_check("双英雄场景选取旧书摊，只新增一本秘籍", books.size() == 1 and local.talent_slot.cards.size() == 2)
	_check("给卡动作已记入玩家台账且选卡结束", local.talent_slot.fired_card_actions.has(beggar.id) and not panel.is_choosing())
	for i in range(8):
		hero_a.recalculate_stats()
		hero_b.recalculate_stats()
		EventBus.talent_slot_updated.emit(local.talent_slot.cards)
		GameManager.refresh_unlocks_all("acquire")
	await get_tree().process_frame
	_check("反复重算和刷新天赋页不会继续发秘籍", _books(local.talent_slot).size() == 1 and local.talent_slot.cards.size() == 2)
	var later_hero = load("res://scenes/units/hero.tscn").instantiate()
	later_hero.hero_data = hero_a.hero_data
	main.get_node("World").add_child(later_hero)
	_check("新英雄加入不会再次领取同一张卡的秘籍", _books(local.talent_slot).size() == 1)
	later_hero.free()

	# 固定种子覆盖多个选取结果，不依赖之前自检留下的随机状态。
	var one_each_time := true
	var saw_normal := false
	var saw_rare := false
	for seed_value in range(24):
		GameManager.players[GameManager.LOCAL_PEER_ID] = GameManager.create_player(GameManager.LOCAL_PEER_ID)
		local = GameManager.get_local_player()
		Rng.set_seed(seed_value)
		GameManager.grant_card(beggar)
		books = _books(local.talent_slot)
		one_each_time = one_each_time and books.size() == 1 and local.talent_slot.cards.size() == 2
		if books.size() == 1:
			if books[0].card_name.contains("绝世"):
				saw_rare = true
			else:
				saw_normal = true
	_check("24 个固定种子每次都只给一本秘籍", one_each_time)
	_check("随机结果覆盖普通和绝世秘籍", saw_normal and saw_rare)
	Rng.reseed_local()
	main.queue_free()
	await get_tree().process_frame
	print("BEGGAR_REGRESSION_RESULT=", JSON.stringify({"checks": checks, "fails": failures, "verdict": "PASS" if failures.is_empty() else "FAIL"}))
	get_tree().quit(0 if failures.is_empty() else 1)
