extends SceneTree
const TEXTS := [
	"开局解锁",
	"根据资质鉴定结果决定是否获得",
	"获得任意一本武学秘籍后20%加入卡池（仅第一次获得后判定）",
	"通过各种获得武学秘籍的效果中随机加入",
	"王八拳满层后每次攻击有4%概率将其替换（保留）为此天赋",
	"猫猫爪满层后每次击杀有7%概率将其替换（保留）为此天赋",
	"泥鳅功满层后每回合有12%概率将其替换（保留）为此天赋",
	"江湖奇遇有概率获得",
	"集齐青龙白虎朱雀玄武四门绝世武学后加入天赋池",
	"获得初出茅庐后加入天赋池",
	"获得灭门之祸，神秘孤儿，失忆青年其中之一后，加入天赋池",
	"获得废弃破庙时，检测是否拥有灭门之祸，是则加入天赋池",
	"通过家族信物效果获得，家族旧部之一",
	"当旧部计数大于等于5时，将本天赋加入天赋池",
	"获得重建家族后，直接获得本天赋，替换灭门之祸",
	"获得我已归来后战胜胜利10回合加入天赋池",
	"通过拜祖大典效果获得",
	"荣光计数大于等于5时加入天赋池",
	"",
]
const NAMES := {
	"老乞丐的旧书摊": "laoqigai", "初出茅庐": "chuchumaolu", "灭门之祸": "mienmen",
	"神秘孤儿": "shenmigu", "失忆青年": "shiyi", "废弃破庙": "feiqipomiao",
	"王八拳": "wangbaquan", "猫猫爪": "maomaozhua", "泥鳅功": "niqiugong",
	"重建家族": "chongjian", "我已归来": "woyiguilai",
}
func _initialize() -> void:
	var Core = load("res://addons/unit_editor/unit_editor_core.gd")
	var ok_n := 0
	for t in TEXTS:
		var r: Dictionary = Core.parse_unlock_condition(t, NAMES)
		var rule: UnlockRule = r["rule"]
		var kind_names: Array = ["UNDECIDED","START","AFTER_CARD","OWNED_IF_ACQUIRE","COLLECT_SET","COUNTER_THRESHOLD","RNG_ONCE","UPGRADE_ON_EVENT","GRANTED_BY_EFFECT","DIRECT_GRANT","WIN_STREAK"]
		var kind_name: String = String(kind_names[rule.kind])
		if r["ok"]:
			ok_n += 1
		print("[probe] ", ("✓ " if r["ok"] else "⚠ "), kind_name, " ids=", rule.card_ids, " 池=", rule.goes_to_pool(), 
			" chance=", rule.chance, " counter=", rule.counter_name, "/", rule.threshold, " tag=", rule.category_tag,
			"  ← ", t.substr(0, 34), ("" if r["ok"] else "  | " + String(r["reason"])))
	print("[probe] 合计：", ok_n, " / ", TEXTS.size(), " 条能自动翻译 ✓")
	quit()
