# tools/talent_importer.gd
# 【解耦 · 2026-10-25】天赋表导入器 —— 从 addons/unit_editor/unit_editor_core.gd 原样拆出 ✓
#   （原「批 34-D 天赋表导入器」段（350-1504 行）✓ 逐字未动 ✗ 纯重构 ✓）
#   设计：① 解析是**纯函数** ✓ 可 headless 测 ✓；② 写 .tres 由调用方做 ✓（编辑器面板 / 导入工具 ✓）
#   ⚠️ 铁律：**认不出的效果一律进 unparsed 清单** ✓ **绝不静默丢弃** ✗（用户明确要求 ✓）
#   好处 ✓：游戏测试（selfcheck）与导入工具不再依赖编辑器插件目录 ✗
class_name TalentImporter
extends RefCounted

const CARDS_DIR := "res://data/cards"   # 卡片目录（与 unit_editor_core 同值 ✓ 解析器扫已有 id 用 ✓）

# ================= 【批 34-D】天赋表导入器（纯逻辑 ✓ 不写文件 ✗）================
#   设计：① 解析是**纯函数** ✓ 可 headless 测 ✓；② 写 .tres 由面板做 ✓（沙箱/权限在编辑器里 ✓）
#   ⚠️ 铁律：**认不出的效果一律进 unparsed 清单** ✓ **绝不静默丢弃** ✗（用户明确要求 ✓）
const IMPORT_COLUMNS := ["id", "名称", "稀有度", "效果描述", "系列", "占格", "解锁", "进化目标", "图标", "效果", "备注", "机制"]
# 【批 34-F】列名**别名** ✓ —— 用户的真实表用的是「描述 / 卡片词条 / 解锁条件」✓ 模板用的是「效果描述 / …」✓
#   两种都认 ✓ 表里多出来的列（卡片词条 / 备注 / 机制）当**忽略**处理 ✓ 不报错 ✗
const IMPORT_COLUMN_ALIASES := {
	"id": ["id", "ID", "编号"],
	"名称": ["名称", "卡名", "名字"],
	"稀有度": ["稀有度", "品质"],
	"效果描述": ["效果描述", "描述", "卡面描述"],
	"系列": ["系列", "所属系列"],
	"占格": ["占格", "占格数"],
	"解锁": ["解锁"],
	"解锁条件": ["解锁条件"],
	"进化目标": ["进化目标", "进化"],
	"图标": ["图标"],
	"效果": ["效果", "效果内容"],
	"备注": ["备注"],
	"机制": ["机制"],
}

# 属性名 → StatType（游戏名 + 常用别名 ✓ 两种都认 ✓）
static func import_attr_map() -> Dictionary:
	return {
		"生命上限": 0, "血量上限": 0, "血上限": 0, "生命": 0, "血": 0, "生命值": 0, "血量": 0,
		"生命恢复": 1, "回血": 1,
		"攻击": 2, "攻击力": 2, "攻击伤害": 2,
		"防御": 3, "护甲": 3, "防御力": 3,
		"移速": 4, "移动速度": 4,
		"攻速": 5, "攻击速度": 5,
		"射程": 6, "攻击距离": 6,
		"技能伤害": 7,
		"冷却缩减": 8, "减cd": 8,
		"力量": 9, "力": 9,
		"敏捷": 10, "敏": 10,
		"智力": 11, "智": 11,
		"全属性": 12, "属性": 12,   # 「属性」单独出现视为全属性 ✓（用户表：`回合结算属性+（层数*2）%` ✓）
		"暴击率": 14, "暴击伤害": 15, "暴伤": 15,
		"吸血": 16, "闪避": 17, "闪避率": 17,
		# 【批 6.18】进攻怪 ✓（用户 2026-10-24：**永久 ✓ 同区相加 ✓**）
		"进攻怪数量": 27, "进攻怪": 27,
		"进攻怪强度": 28,
		# 【批 6.20】击杀金币 ✓
		"击杀金币": 29,
		"经验获取": 18,
		"物理穿透": 19, "物穿": 19,
		"法术穿透": 20, "法穿": 20,
		"修炼速度": 21,   # 批 34-I（武学系统）
		"天赋上限": 22, "卡槽上限": 22,   # 批 34-M（用户：卡槽上限 = 天赋上限 ✓ 同一个概念 ✓）
		"幸运": 23,
		"最终伤害": 24, "受伤减免": 25, "固定穿透": 26,   # 批 34-O（用户表特殊属性 ✓）
	}

# 单条效果解析 ✓ 返回 {ok, ...} 或 {ok=false, reason}
#   支持：<前缀><属性名><+|-|×><数值>[%]  ；前缀 = "静态基础" | "基础" | "静态" | ""
# 【批 34-N】**说明文字判定**（第二版 ✓ 收紧 ✗ 第一版太松会吞真效果 ✗）
#   规则：**宁可待补变多，也不能把真效果当说明吞掉** ✓（用户铁律：不静默丢弃 ✗）
#   → 只有「纯数字/单位/时间」这种才算说明 ✓ 其余一律进待补 ✓
static func _is_prose(t: String) -> bool:
	var s := t.strip_edges()
	if s == "":
		return true
	# ① 有运算符 → 真效果 ✓
	for op in ["+", "-", "×"]:
		if s.find(op) >= 0:
			return false
	# ② 以百分比结尾（`受伤减免20%` ✓）→ 真效果 ✓
	if s.ends_with("%"):
		return false
	# ③ 含效果类关键词 → 真效果 ✓
	for kw in ["伤害", "减免", "提升", "提高", "反弹", "吸取", "护盾", "封印", "灼烧", "斩杀", "命中", "闪避"]:
		if s.find(String(kw)) >= 0:
			return false
	# ④ 其余（`持续9秒` / `CD60 秒` / `最高叠10层` / `1%仙人之姿` / `崩天一击：每隔7秒`）→ 说明 ✓
	return true

# 【批 34-L】合并写法拆分 ✓：`物理，法术穿透+50` / `物理和法术穿透+10%` / `攻击力/生命值+40%` ✓
#   拆成多条独立 token ✓（值对两者都生效 ✓）→ 由 parse_effect_token **递归**处理 ✓
static func _split_merged(t: String) -> Array:
	var amap := import_attr_map()
	# ① 「A，法术穿透+50」/「A和法术穿透」/「A、法术穿透」→ 两条 ✓
	for pair in [["物理，法术穿透", "物理穿透"], ["物理、法术穿透", "物理穿透"], ["物理和法术穿透", "物理穿透"]]:
		if t.find(pair[0]) >= 0:
			var rest2 := t.replace(pair[0], "").strip_edges()
			var vp := ""
			for k in amap.keys():
				if rest2.begins_with(String(k)):
					vp = rest2.substr(String(k).length())
					break
			if vp != "":
				return [String(pair[1]) + vp, "法术穿透" + vp]
	# ② 「攻击力/生命值+40%」→ 两条 ✓
	for sep in ["/"]:
		var idx := t.find(sep)
		if idx <= 0:
			continue
		var left := t.substr(0, idx).strip_edges()
		var right := t.substr(idx + 1).strip_edges()
		var val_part := ""
		# 【批 34-R】取**最长**匹配 ✗ 不能取第一个（`生命值` 会被 `生命` 抢先 ✗ → 剩下 `值+40%` ✗）
		var best_r := ""
		for k in amap.keys():
			if right.begins_with(String(k)) and String(k).length() > best_r.length():
				best_r = String(k)
		if best_r != "":
			val_part = right.substr(best_r.length())
		if val_part != "":
			return [left + val_part, right]
	# 【批 34-R】`物理穿透和法术穿透+10%`：两侧都是属性 → 拆两条 ✓
	if t.find("和") >= 0:
		var idxh := t.find("和")
		var lh := t.substr(0, idxh).strip_edges()
		var rh := t.substr(idxh + 1).strip_edges()
		var valh := ""
		var best_h := ""
		for k in amap.keys():
			if rh.begins_with(String(k)) and String(k).length() > best_h.length():
				best_h = String(k)
		if best_h != "":
			valh = rh.substr(best_h.length())
		if amap.has(lh) and valh != "":
			return [lh + valh, rh]
	return []

# 【批 6.15】**标签剥离**（公共 ✓）—— 用户写法是「名字：效果」✓，标签可能：
#   ① 全角 `：` ✓ ② **半角 `:`** ✓ ③ **多层**（`A：B：效果` ✓）④ 位置 ≤16 ✓
#   ⚠️ 必须**所有**解析入口都过一遍 ✗ —— 只给 `parse_effect_token` 加过 ✓ → `_parse_settle_token` 拿原始文本 ✗
#     → `断刃死卫：结算攻击力+3%` 找不到开头的「结算」✓ → 掉进待补 ✗（用户表实测 ✓）
static func strip_label_prefix(s: String) -> String:
	var t := s.strip_edges()
	for _i in range(3):
		var sp1: int = t.find("：")
		var sp2: int = t.find(":")
		var at: int = -1
		if sp1 >= 0:
			at = sp1
		if sp2 >= 0 and (at < 0 or sp2 < at):
			at = sp2
		if at < 0 or at > 16:
			break
		var after: String = t.substr(at + 1).strip_edges()
		if after == "":
			break
		t = after
	return t

# 【批 6.21】**对残血敌人增伤** ✓（整句匹配 ✗ 不能先按「，」拆 ✓）
#   用户写法：`对血量低于25% 的敌人，伤害提升 50%` ✓（注意**空格** ✓ 和 **「的 敌人」** ✓）
#   → `DamageModifier{MULTIPLY, value=50%, scope=ATTACKER, cond=VICTIM_HP_BELOW, cond_param=25%}` ✓
static func parse_low_hp_damage(tok: String) -> Dictionary:
	var t := strip_label_prefix(tok)
	var re := RegEx.create_from_string("对\\s*血量\\s*低于\\s*([0-9.]+)\\s*%\\s*的?\\s*敌人\\s*[，,]\\s*伤害(?:提升|提高|增加)\\s*([0-9.]+)\\s*%")
	var m := re.search(t)
	if m == null:
		return {"ok": false}
	var dm := DamageModifier.new()
	dm.kind = DamageModifier.Kind.MULTIPLY
	dm.value = float(m.get_string(2)) * 0.01
	dm.scope = DamageModifier.Scope.ATTACKER
	dm.cond = DamageModifier.Cond.VICTIM_HP_BELOW
	dm.cond_param = float(m.get_string(1)) * 0.01
	dm.id = "low_hp_" + m.get_string(1)
	return {"ok": true, "res": dm}

static func parse_effect_token(tok: String) -> Dictionary:
	var t := tok.strip_edges()
	# 【批 34-L】先试合并写法 ✓（会递归回来 ✓ 不会死循环 ✓ 因为子 token 里不再有分隔符 ✓）
	var merged := _split_merged(t)
	if merged.size() > 1:
		var subs: Array = []
		for m in merged:
			var r2 := parse_effect_token(String(m))
			if not r2["ok"]:
				return {"ok": false, "reason": "合并写法的一半认不出：" + String(r2["reason"])}
			subs.append(r2)
		return {"ok": true, "kind": "stat_multi", "parts": subs}
	# 【批 34-F】用户的写法是「名字：数值效果」✓（例：`仙姿：基础全属性成长+9` ✓）→ 剥掉 `标签：` 前缀 ✓
	# 【批 6.15 修】**用户表里实测的三个盲点** ✗（32 条待补里至少 5 条是这个词法问题 ✓）：
	#   ① **半角冒号 `:`** 不认 ✗（`大难不死:幸运+3` ✓ → 现在认 ✓）
	#   ② 只剥**一层** ✗（`A：B：效果` ✓ → 现在最多剥 3 层 ✓）
	#   ③ 位置上限 12 太紧 ✗ → 放宽到 16 ✓
	t = strip_label_prefix(t)
	# 全角括号包着的一句（例：「（此天赋不占格）」✓）→ 取里面 ✓
	if t.begins_with("（") and t.ends_with("）"):
		t = t.substr(1, t.length() - 2).strip_edges()
	if t == "":
		return {"ok": false, "reason": "空"}
	# 【批 6.15】**「结算」类在这里也认** ✓ —— 旧版只在表格循环里调 `_parse_settle_token` ✗
	#   → 任何**直接**调 `parse_effect_token("结算攻击力+3%")` 的地方都掉待补 ✗（实测 `kind=-` ✓）
	#   ⚠️ 不会递归死循环 ✗：`_parse_settle_token` 去掉「结算」后再调回来 ✓ 那时已无「结算」✓
	var settle := _parse_settle_token(t)
	if settle["ok"]:
		return {"ok": true, "kind": "settle_effect", "res": settle.get("res", null), "reason": settle.get("reason", "")}
	# 【批 6.22】`金币+3000` ✓ —— `GoldEffect`（extends ActionEffect ✓ FLAT/PERCENT ✓）**早就有了** ✗
	#   ⚠️ 旧版只在「触发类的效果子句」里认金币 ✗（`每击杀1只，金币+10` ✓）→ 独立的 `金币+N` 掉待补 ✗
	if t.begins_with("金币") or t.begins_with("加金币"):
		# ⚠️ 用 `_extract_num`（**提取**数字 ✓）不是 `_import_num`（**整串解析** ✗ 会返回 null ✓ 实测 ✓）
		var gv : Variant = _extract_num(t)
		if gv == null:
			return {"ok": false, "reason": "金币缺数值"}
		var ge := GoldEffect.new()
		ge.gold_mode = GoldEffect.GoldMode.FLAT
		ge.gold_amount = int(gv)
		ge.description = tok
		return {"ok": true, "kind": "gold", "res": ge}
	# 【批 6.22】**全队作用域** ✓（用户表：`全队获得天赋上限+1` ✓）
	#   ⚠️ `TARGET_TEAM` 本来就是卡的默认作用域 ✓（卡效果对全队生效 ✓）→ 词上**只是修饰语** ✓ 剥掉即可 ✓
	for _team in ["全队获得", "全队", "队友获得", "队友"]:
		if t.begins_with(_team):
			t = t.substr(_team.length()).strip_edges()
			break
	if t == "此天赋不占格" or t == "不占格":
		return {"ok": true, "kind": "occupy_false"}
	var amap := import_attr_map()
	var prefix := ""
	var to_base := false
	var was_static := false
	for p in ["静态基础", "基础", "静态"]:
		if t.begins_with(p):
			prefix = p
			t = t.substr(p.length())
			break
	if prefix == "基础" or prefix == "静态基础":
		to_base = true
	if prefix == "静态" or prefix == "静态基础":
		was_static = true
	# 【批 34-R】**数字在前**写法 ✓：`+1天赋上限` / `+1刷新次数` ✓
	var lead := ""
	var lead_i := 0
	if t.begins_with("+"):
		lead_i = 1
	while lead_i < t.length() and t.substr(lead_i, 1) >= "0" and t.substr(lead_i, 1) <= "9":
		lead += t.substr(lead_i, 1)
		lead_i += 1
	if lead != "" and lead_i < t.length():
		var tail_name := t.substr(lead_i).strip_edges()
		# 【批 34-U】`25%全属性` ✓ 百分号在数字后面、属性名前面 ✓（用户写法 ✓）
		var is_pct_lead := false
		if tail_name.begins_with("%"):
			is_pct_lead = true
			tail_name = tail_name.substr(1).strip_edges()
		var amap_lead := import_attr_map()
		for k in amap_lead.keys():
			if tail_name.begins_with(String(k)):
				return {"ok": true, "kind": "stat", "stat": int(amap_lead[k]), "value_type": 1 if is_pct_lead else 0, "value": float(lead), "to_base": false, "static": not is_pct_lead}
	# 【批 6.16 · P2】`伤害额外提升22%` / `伤害提升X%` / `伤害提高X%` → **最终伤害**(24) ✓
	#   ⚠️ 必须放在属性名扫描**之前** ✗ —— 「伤害」本身在**说明文字关键词表**里 ✓（防吞 prose ✓）
	#   → 走通用扫描会掉待补 ✓（用户表实测 ✓）
	# 【批 6.17】**`和` 连接的双属性** ✓（用户表：`每次攻击增加5%攻速和伤害` ✓）
	#   写法：`增加X%攻速和伤害` / `X%攻速和伤害` → **攻速+ X% ✓ 最终伤害+ X%** ✓（一个数值给两个属性 ✓）
	var and_re := RegEx.create_from_string("(?:增加|提高|提升)?\\s*([0-9.]+)\\s*%\\s*攻速和伤害")
	var and_m := and_re.search(t)
	if and_m != null:
		var v: float = float(and_m.get_string(1))
		return {"ok": true, "kind": "stat_multi", "parts": [
			{"ok": true, "kind": "stat", "stat": int(import_attr_map().get("攻速", 4)), "value_type": 1, "value": v, "to_base": false},
			{"ok": true, "kind": "stat", "stat": 24, "value_type": 1, "value": v, "to_base": false},
		]}
	# 【批 6.21】**对残血敌人增伤** ✓（用户表：`对血量低于25% 的敌人，伤害提升 50%` ✓）
	#   → `DamageModifier{ MULTIPLY, value=Y%, scope=ATTACKER, cond=VICTIM_HP_BELOW, cond_param=X% }` ✓
	var vh_re := RegEx.create_from_string("对血量低于\\s*([0-9.]+)\\s*%\\s*的?敌人[，,]\\s*伤害(?:提升|提高)\\s*([0-9.]+)\\s*%")
	var vh_m := vh_re.search(t)
	if vh_m != null:
		var dm2 := DamageModifier.new()
		dm2.kind = DamageModifier.Kind.MULTIPLY
		dm2.value = float(vh_m.get_string(2)) * 0.01
		dm2.scope = DamageModifier.Scope.ATTACKER
		dm2.cond = DamageModifier.Cond.VICTIM_HP_BELOW
		dm2.cond_param = float(vh_m.get_string(1)) * 0.01
		dm2.id = "low_hp_%s" % vh_m.get_string(1)
		return {"ok": true, "kind": "damage_modifier", "res": dm2}
	# 【批 6.17】**吸血** ✓（用户表：`命中敌人回复伤害 20% 的生命值` ✓）
	#   ⚠️ 机制**早就实现了** ✗（`damage_pipeline` 批 13-A 就有 LIFESTEAL ✓）→ 这里只补**词法** ✓
	var ls_re := RegEx.create_from_string("(?:回复|吸取|吸收)伤害\\s*([0-9.]+)\\s*%")
	var ls_m := ls_re.search(t)
	if ls_m != null:
		var lv: float = float(ls_m.get_string(1)) * 0.01
		return {"ok": true, "kind": "stat", "stat": int(import_attr_map().get("吸血", -1)), "value_type": 1, "value": lv * 100.0, "to_base": false}
	var dm := RegEx.create_from_string("伤害(?:额外)?(?:提升|提高)\\s*([0-9.]+)\\s*%")
	var dmm := dm.search(t)
	if dmm != null:
		return {"ok": true, "kind": "stat", "stat": 24, "value_type": 1, "value": float(dmm.get_string(1)), "to_base": false}
	# 属性名（最长匹配 ✓ 防「攻击」吃掉「攻击力」）
	var best := ""
	for k in amap.keys():
		if t.begins_with(k) and String(k).length() > best.length():
			best = k
	if best == "":
		return {"ok": false, "reason": "认不出属性名（写「备注」列，我来补）"}
	var rest := t.substr(best.length()).strip_edges()
	var stat: int = amap[best]
	# 成长：X成长+N → GrowthEffect ✓
	if rest.begins_with("成长"):
		var gnum : Variant = _import_num(rest.substr(2))
		if gnum == null:
			return {"ok": false, "reason": "成长缺数值"}
		return {"ok": true, "kind": "growth", "stat": stat, "value": gnum}
	# 【批 34-K】**层数表达式** ✓：`攻击力+（层数*500）` / `攻速+（层数*10）%` / `全属性 +（层数 * 250）` ✓
	#   翻译成 `per_layer_value` ✓ 由 hero 把该卡层数放进 context ✓（批 34-J 已做好 ✓）
	if rest.find("层数") >= 0:
		var star := rest.find("*")
		if star < 0:
			star = rest.find("×")
		if star < 0:
			return {"ok": false, "reason": "层数表达式缺 *倍数"}
		var numtxt := ""
		for i in range(star + 1, rest.length()):
			var ch := rest.substr(i, 1)
			if ch >= "0" and ch <= "9":
				numtxt += ch
			elif numtxt != "":
				break
		if numtxt == "":
			return {"ok": false, "reason": "层数表达式缺倍数数字"}
		var is_pct2 := rest.strip_edges().ends_with("%")
		return {"ok": true, "kind": "stat", "stat": stat, "value_type": 1 if is_pct2 else 0,
			"value": 0.0, "to_base": to_base, "static": false, "per_layer": float(numtxt)}
	# 运算符
	var op := ""
	for o in ["+", "-", "×", "x", "X", "*"]:
		if rest.begins_with(o):
			op = o
			break
	if op == "":
		# 【批 34-R】**无运算符**写法 ✓：`受伤减免20%` / `闪避+15%` 之外的 `闪避15%` ✓
		#   只在「属性名后面直接跟数字」时才接受 ✓（防散文误判 ✗）
		var digits := ""
		for i in range(rest.length()):
			var ch := rest.substr(i, 1)
			if ch >= "0" and ch <= "9":
				digits += ch
			elif digits != "":
				break
		if digits == "":
			return {"ok": false, "reason": "缺 +数值 / ×倍率"}
		var tail := rest.substr(rest.find(digits) + digits.length()).strip_edges()
		var is_pct3 := rest.strip_edges().ends_with("%")
		# 数字后面只能跟 % / 空 / 括号注释 ✓，否则当散文 ✗
		if tail != "" and tail != "%" and not tail.begins_with("（") and not tail.begins_with("("):
			return {"ok": false, "reason": "属性名后面不像数值"}
		if is_pct3:
			return {"ok": true, "kind": "stat", "stat": stat, "value_type": 1, "value": float(digits), "to_base": to_base, "static": false}
		return {"ok": true, "kind": "stat", "stat": stat, "value_type": 0, "value": float(digits), "to_base": to_base, "static": true}
	var num_txt := rest.substr(1).strip_edges()
	var is_pct := num_txt.ends_with("%")
	if is_pct:
		num_txt = num_txt.substr(0, num_txt.length() - 1).strip_edges()
	var numv : Variant = _import_num(num_txt)
	if numv == null:
		return {"ok": false, "reason": "数值不是数字"}
	var v: float = float(numv)
	if op == "-":
		v = -v
	if op in ["×", "x", "X", "*"]:
		# ×1.2 = +20% ✓
		return {"ok": true, "kind": "stat", "stat": stat, "value_type": 1, "value": (v - 1.0) * 100.0, "to_base": to_base, "static": was_static}
	if is_pct:
		if was_static:
			return {"ok": false, "reason": "「静态 + 百分比」暂不支持（写「备注」列，我来补）"}
		return {"ok": true, "kind": "stat", "stat": stat, "value_type": 1, "value": v, "to_base": to_base, "static": false}
	# 固定值：默认绿字 ✓ 带「基础」= 白字 ✓（两者都是静态 ✓）
	return {"ok": true, "kind": "stat", "stat": stat, "value_type": 0, "value": v, "to_base": to_base, "static": true}

# 数字解析（支持负数 / 小数 ✓）返回 null = 不是数字
static func _import_num(s: String) -> Variant:
	var t := s.strip_edges()
	if t == "":
		return null
	if not t.is_valid_float():
		return null
	return float(t)

# 整表解析 ✓ 返回 {cards: Array[CardData], errors: Array, unparsed: Array}
#   ⚠️ `unparsed` = 认不出的效果（**带行号和原因** ✓ 绝不静默丢弃 ✗ 用户明确要求 ✓）
static func parse_talent_table(csv_text: String) -> Dictionary:
	# 【批 34-N】新增 `notes` ✓ = **说明文字**（`持续9秒` / `CD60秒` / `1%仙人之姿` 这种 ✓）
	#   ⚠️ **不是丢弃** ✗ —— 单独列出来给你看 ✓（用户铁律：不静默丢弃 ✗）；它们也**不算待补** ✓
	var out := {"cards": [], "errors": [], "unparsed": [], "notes": []}
	var lines := csv_text.split("\n")
	var header: Array = []
	var header_idx := -1
	for i in range(lines.size()):
		var ln := String(lines[i]).strip_edges()
		if ln == "" or ln.begins_with("#"):
			continue
		header = _csv_split(ln)
		header_idx = i
		break
	if header_idx < 0:
		out["errors"].append("表格是空的")
		return out
	var col := {}
	for ci in range(header.size()):
		col[String(header[ci]).strip_edges()] = ci
	# 【批 34-F】必填列**只有「名称」** ✓ —— id 可以空（占位 ✓ 用户后续填拼音 ✓）；效果描述可以空 ✓
	var has_name_col := false
	for nm in (IMPORT_COLUMN_ALIASES["名称"] as Array):
		if col.has(nm):
			has_name_col = true
			break
	if not has_name_col:
		out["errors"].append("缺必需列：名称（别名也行：卡名 / 名字）")
	var has_id_col := false
	for nm in (IMPORT_COLUMN_ALIASES["id"] as Array):
		if col.has(nm):
			has_id_col = true
			break
	if not has_id_col:
		out["unparsed"].append("表里没有 id 列 ✓ 会用 card_行号 占位 ✓ —— 导出前请填**拼音 id** ✓（用户规则 ✓）")
	if not out["errors"].is_empty():
		return out
	var seen := {}
	var used := _existing_card_ids()
	for ri in range(header_idx + 1, lines.size()):
		var raw := String(lines[ri]).strip_edges()
		if raw == "" or raw.begins_with("#"):
			continue
		var row_no := ri + 1
		var row := _csv_split(raw)
		var id := _cell(row, col, "id").to_lower()
		if id == "":
			id = "card_%d" % row_no   # 占位 ✓ 提示见上 ✓
		if not _import_valid_id(id):
			out["errors"].append("第 %d 行：id「%s」只能用拼音小写字母/数字" % [row_no, id])
			continue
		# 重名 → **自动加 1、2**（用户定的规则 ✓）
		var base_id := id
		var n := 1
		while seen.has(id) or used.has(id):
			id = "%s%d" % [base_id, n]
			n += 1
		seen[id] = true
		var rar_txt := _cell(row, col, "稀有度")
		# 【批 34-F】稀有度**可空** ✓（辅助卡如「神秘高人 / 江湖奇遇 / 练皮」没有稀有度 ✓）→ 默认 R ✓ 不丢卡 ✗
		var rar: int = 0 if rar_txt == "" else _import_rarity(rar_txt)   # 0 = R ✓
		if rar < 0:
			out["errors"].append("第 %d 行：稀有度「%s」不合法（R/SR/SSR/UR/SP/EX）" % [row_no, _cell(row, col, "稀有度")])
			continue
		var card := CardData.new()
		card.id = id
		card.card_name = _cell(row, col, "名称")
		card.rarity = rar
		card.effect_text = _cell(row, col, "效果描述")
		card.unlock_condition = _cell(row, col, "解锁条件")
		# 【批 34-F】卡片词条 → tags ✓（split 中英文逗号 ✓）
		var tag_raw := _cell(row, col, "卡片词条")
		if tag_raw != "":
			for tg in tag_raw.replace(",", "，").split("，"):
				var tag_one := String(tg).strip_edges()
				if tag_one != "":
					card.tags.append(tag_one)
		card.evolution_target = _cell(row, col, "进化目标")
		var icon_p := _cell(row, col, "图标")
		if icon_p != "" and ResourceLoader.exists(icon_p):
			card.icon = load(icon_p)
		var sid := _cell(row, col, "系列")
		if sid != "":
			var sp := "res://data/series/%s.tres" % sid
			if ResourceLoader.exists(sp):
				card.series = load(sp)
			else:
				out["errors"].append("第 %d 行：系列「%s」不存在" % [row_no, sid])
		# 解锁
		var unlock := _cell(row, col, "解锁")
		if unlock == "开局":
			card.unlock_series_count = 0
		elif unlock.begins_with("系列:"):
			var parts := unlock.split(":")
			if parts.size() >= 3 and String(parts[2]).is_valid_int():
				card.unlock_series_count = String(parts[2]).to_int()
				var sp2 := "res://data/series/%s.tres" % String(parts[1])
				if ResourceLoader.exists(sp2):
					card.unlock_series = load(sp2)
			else:
				out["errors"].append("第 %d 行：解锁「%s」写法不对（应是 开局 / 系列:系列ID:张数）" % [row_no, unlock])
		else:
			card.unlock_series_count = 999   # 留空 = 不解锁 ✓（安全默认 ✓ 防玩家包开局全解锁 ✗）
		# 占格
		var occupying := true
		var occ := _cell(row, col, "占格")
		if occ != "":
			occupying = occ != "0" and occ.to_lower() != "false"
		# 效果串
		# 【批 6.31】把「效果」列**原文**也存下来 ✓（用户要看到自己写的字 ✓ 不是只给系统解析 ✓）
		card.source_effects_text = String(_cell(row, col, "效果"))
		for tok in _split_effects(_cell(row, col, "效果")):
			# 【批 34-D】先试**触发类**（含「，」且触发词认得 ✓）→ 再试普通属性效果 ✓
			var cr := parse_conditional_token(tok)
			if cr["ok"]:
				var ir := _build_clause_effect(String(cr["body"]))
				# 【批 6.24】**附加字段** ✓：概率 / 冷却 → 设到条件效果上 ✓（必须在同一个 if 块里 ✓）
				if ir.get("ok", false) and cr.get("res") != null:
					var ce_tmp = cr["res"]
					if ir.has("chance"):
						ce_tmp.chance = float(ir["chance"])
					if ir.has("cooldown"):
						ce_tmp.cooldown = float(ir["cooldown"])
				if not ir["ok"]:
					out["unparsed"].append("第 %d 行「%s」：%s → %s" % [row_no, card.card_name, tok, ir["reason"]])
					continue
				var ce := ConditionalEffect.new()
				ce.mode = int(cr["mode"])
				ce.trigger = int(cr["trigger"])
				ce.trigger_param = float(cr["param"])
				var ires = ir["res"]
				if ires is ActionEffect:
					ce.actions.append(ires)
				else:
					ce.effects.append(ires)
				card.conditional_effects.append(ce)
				continue
			# 【批 34-Q】计数器 ✓（`荣光+1` / `旧部+1` ✓）
			var ct := parse_counter_token(tok)
			if ct["ok"]:
				card.actions.append(ct["res"])
				continue
			# 【批 34-U】受伤触发的临时 buff ✓（`受到伤害时，临时增加25%全属性，持续9秒` ✓）
			var dt := _parse_damage_taken_token(tok)
			if dt["ok"]:
				card.conditional_effects.append(dt["res"])
				continue
			# 【批 34-P】「结算」类 ✓ = 波次结算时给 ✓（用户拍板 ✓）
			var st_settle := _parse_settle_token(tok)
			if st_settle["ok"]:
				card.conditional_effects.append(st_settle["res"])
				continue
			# 【批 34-G】获得卡类（随机获得 / 复制 ✓）→ GrantCardEffect ✓（放在属性解析之前 ✓ 它优先 ✓）
			var gr0 := parse_grant_token(tok)
			if gr0["ok"]:
				card.actions.append(gr0["res"])
				continue
			# 【批 34-F】用户的写法在**同一行**用「，」串多个效果 ✓（例：`基础全属性成长+9，修炼速度+9，经验获取+99%`）
			#   顺序：先整条试**触发类** ✓（`每击杀1只，金币+10` 里的，是触发分隔 ✓ 不能拆 ✗）
			#   再按「，」拆成多条普通效果 ✓
			# 【批 6.21】**整句匹配必须在「，」拆分之前** ✗ —— 否则正则只看到半句 ✓
			var lh := parse_low_hp_damage(tok)
			if lh["ok"]:
				card.damage_modifiers.append(lh["res"])
				continue
			var sub_tokens: Array = [tok]
			if tok.find("，") >= 0:
				sub_tokens = []
				for piece in tok.split("，"):
					if String(piece).strip_edges() != "":
						sub_tokens.append(String(piece).strip_edges())
			for sub_tok in sub_tokens:
				var pr := parse_effect_token(sub_tok)
				if not pr["ok"]:
					# 【批 34-N】**识别说明文字** ✓：既没有属性名、也没有动作关键词 → 是散文说明 ✓（不是效果 ✗）
					if _is_prose(sub_tok):
						out["notes"].append("第 %d 行「%s」：%s" % [row_no, card.card_name, sub_tok])
					else:
						out["unparsed"].append("第 %d 行「%s」：%s → %s" % [row_no, card.card_name, sub_tok, pr["reason"]])
					continue
				# 【批 34-L】合并写法 → 展开成多条属性效果 ✓
				if String(pr["kind"]) == "stat_multi":
					for one in pr["parts"]:
						var se_m := StatModifierEffect.new()
						se_m.stat_type = int(one["stat"])
						se_m.value_type = int(one["value_type"])
						se_m.value = float(one["value"])
						se_m.apply_to_base = bool(one["to_base"])
						se_m.pool = StatModifierEffect.ValuePool.BASE if bool(one["to_base"]) else StatModifierEffect.ValuePool.BONUS
						se_m.per_layer_value = float(one.get("per_layer", 0.0))
						se_m.description = sub_tok
						card.effects.append(se_m)
					continue
				match String(pr["kind"]):
					"occupy_false":
						occupying = false
					"growth":
						var ge := GrowthEffect.new()
						ge.growth_stat_type = int(pr["stat"])
						ge.growth_value = float(pr["value"])
						ge.description = tok
						card.effects.append(ge)
					# 【批 6.22】`金币+N` → GoldEffect（extends ActionEffect ✓ 挂 card.actions ✓）
					"gold":
						if pr["res"] != null:
							card.actions.append(pr["res"])
					# 【批 6.21】`对残血敌人增伤` → DamageModifier ✓（走修正器层 ✗ 不进 StatType ✓）
					"damage_modifier":
						if pr["res"] != null:
							card.damage_modifiers.append(pr["res"])
					"stat":
						var se := StatModifierEffect.new()
						se.stat_type = int(pr["stat"])
						se.value_type = int(pr["value_type"])
						se.value = float(pr["value"])
						se.apply_to_base = bool(pr["to_base"])
						# 固定值：带「基础」进白字池 ✓ 否则绿字池 ✓（百分比走 apply_to_base ✓ pool 无关 ✓）
						se.pool = StatModifierEffect.ValuePool.BASE if bool(pr["to_base"]) else StatModifierEffect.ValuePool.BONUS
						# 【批 34-K】层数表达式 ✓（`攻击力+（层数*500）` ✓）
						se.per_layer_value = float(pr.get("per_layer", 0.0))
						se.description = tok
						card.effects.append(se)
		card.is_occupying = occupying
		out["cards"].append(card)
	# 【批 34-F·第二遍】解锁条件文字 → UnlockRule ✓
	#   必须**全表读完**再做 ✓ —— 因为「获得初出茅庐后」要查全表的 名称→id ✓
	var name_to_id := {}
	for c2 in out["cards"]:
		name_to_id[String(c2.card_name)] = String(c2.id)
	for c2 in out["cards"]:
		var cond := String(c2.unlock_condition)
		if cond.strip_edges() == "":
			continue   # 空条件 = 未定 ✓ 不进待补（表里大部分是空的 ✓ 不刷屏 ✗）
		var ur := parse_unlock_condition(cond, name_to_id)
		c2.unlock_rule = ur["rule"]
		if not ur["ok"]:
			out["unparsed"].append("「%s」解锁条件：%s → %s" % [c2.card_name, cond, String(ur["reason"])])
	return out

static func _existing_card_ids() -> Dictionary:
	var d := {}
	var da := DirAccess.open(CARDS_DIR)
	if da != null:
		for f in da.get_files():
			if String(f).ends_with(".tres"):
				d[String(f).get_basename()] = true
	return d

static func _import_valid_id(id: String) -> bool:
	if id == "":
		return false
	for i in range(id.length()):
		var c := id.substr(i, 1)
		if not ((c >= "a" and c <= "z") or (c >= "0" and c <= "9")):
			return false
	return true

static func _import_rarity(s: String) -> int:
	match s.strip_edges().to_upper():
		"R": return 0
		"SR": return 1
		"SSR": return 2
		"UR": return 3
		"SP": return 4
		"EX": return 5
	return -1

static func _csv_split(line: String) -> Array:
	var out: Array = []
	for c in line.split(","):
		var v := String(c).strip_edges()
		# 【批 34-F】剥引号 ✓（Excel 导出的 CSV 里含逗号/分号的单元格会被加引号 ✓ 原实现没剥 ✗）
		if v.begins_with("\"") and v.ends_with("\"") and v.length() >= 2:
			v = v.substr(1, v.length() - 2)
		out.append(v.strip_edges())
	return out

static func _cell(row: Array, col: Dictionary, name: String) -> String:
	# 【批 34-F】先按规范名找 ✓ 找不到再逐个试别名 ✓（用户的真实表列名不一样 ✓）
	var names: Array = [name]
	if IMPORT_COLUMN_ALIASES.has(name):
		names = IMPORT_COLUMN_ALIASES[name]
	for nm in names:
		if col.has(nm):
			var i: int = col[nm]
			if i < 0 or i >= row.size():
				return ""
			return String(row[i]).strip_edges()
	return ""

# 多条效果：中文分号 / 英文分号 / 换行 都当分隔 ✓（用户可在 Excel 里 Alt+Enter ✓）
static func _split_effects(txt: String) -> Array:
	var out: Array = []
	var cur := ""
	for i in range(txt.length()):
		var c := txt.substr(i, 1)
		if c == "；" or c == ";" or c == "\n" or c == "\r":
			if cur.strip_edges() != "":
				out.append(cur.strip_edges())
			cur = ""
		else:
			cur += c
	if cur.strip_edges() != "":
		out.append(cur.strip_edges())
	return out

# ---------- 【批 34-D 第 3 步】触发类效果解析 ----------
#   用户在「效果」列写：`<触发子句>，<效果子句>` ✓ 例：`每击杀1只，金币+10` / `波次结算后，全属性+10%`
#   触发子句（回合 = 波 ✓ 用户定的）：
#     每击杀N只 → KILL + REPEAT（每跨 N 就叠一次 ✓）
#     击杀N只   → KILL + ONCE（只一次 ✓）
#     本波开始时 / 本回合开始时 → WAVE_STARTED + REPEAT（累计 ✓）
#     波次结算后 / 回合结算后 → WAVE_CLEARED + REPEAT（累计 ✓）
#     残血N%以下 → HP_BELOW + TOGGLE（条件满足才生效 ✓）
#     等级N时   → HERO_LEVEL_UP + ONCE ✓
#   效果子句：属性加成（走 parse_effect_token ✓）或 `金币+N` ✓
#   ⚠️ 认不出 → 返回 {ok=false, reason} ✓ 进待补清单 ✓ 绝不静默丢弃 ✗
static func parse_conditional_token(tok: String) -> Dictionary:
	var t := tok.strip_edges()
	if t.find("：") >= 0 and t.find("：") <= 12:
		t = t.substr(t.find("：") + 1).strip_edges()   # 【批 34-F】剥「标签：」前缀 ✓
	var sep := ""
	for s in ["，", ",", "→"]:
		if t.find(s) >= 0:
			sep = s
			break
	if sep == "":
		return {"ok": false, "reason": "不像触发类（缺「，」）"}
	var parts := t.split(sep)
	if parts.size() < 2:
		return {"ok": false, "reason": "触发类应写成「触发条件，效果」"}
	var head := String(parts[0]).strip_edges()
	var body := String(parts[1]).strip_edges()
	var trig := -1
	var param := 0.0
	var mode := -1
	# 每击杀N只
	if head.begins_with("每击杀") or head.begins_with("每杀"):
		var n : Variant = _extract_num(head)
		trig = 4   # KILL
		param = n if n != null else 1.0
		mode = 3   # REPEAT
	elif head.begins_with("击杀") or head.begins_with("杀"):
		var n2 : Variant = _extract_num(head)
		trig = 4
		param = n2 if n2 != null else 1.0
		mode = 1   # ONCE
	elif head.find("波次开始") >= 0 or head.find("回合开始") >= 0 or head.find("本波") >= 0 or head.find("本回合") >= 0:
		trig = 2   # WAVE_STARTED
		mode = 3
	elif head.find("波次结算") >= 0 or head.find("回合结算") >= 0 or head.find("波次结束") >= 0 or head.find("每回合") >= 0:
		trig = 3   # WAVE_CLEARED
		mode = 3
	# 【批 6.16 · P2】新增触发词 ✓（用户表实测 4 条 ✗）
	elif head.find("每次攻击") >= 0 or head.find("攻击时") >= 0 or head.find("每次普通攻击") >= 0:
		trig = 8   # DAMAGE_DEALT
		mode = 3
	elif head.find("技能命中") >= 0 or head.find("命中敌人") >= 0 or head.find("命中时") >= 0:
		trig = 6   # SKILL_CAST
		mode = 3
	elif head.find("每过一波") >= 0 or head.find("每波") >= 0 or head.find("每回合") >= 0:
		trig = 3   # WAVE_CLEARED
		mode = 3
	elif head.find("每秒") >= 0:
		trig = 1   # TIME_AFTER
		param = 1.0
		mode = 3
	elif head.find("残血") >= 0 or head.find("血量低于") >= 0 or head.find("生命低于") >= 0:
		var p : Variant = _extract_num(head)
		if p == null:
			return {"ok": false, "reason": "残血要写百分比，例：残血30%以下"}
		trig = 0   # HP_BELOW
		param = p / 100.0
		mode = 2   # TOGGLE
	elif head.find("等级") >= 0:
		var lv : Variant = _extract_num(head)
		if lv == null:
			return {"ok": false, "reason": "等级触发要写数字，例：等级5时"}
		trig = 5   # HERO_LEVEL_UP
		param = lv
		mode = 1
	else:
		return {"ok": false, "reason": "认不出触发条件（支持：每击杀/击杀/本波开始/波次结算/残血/等级）"}
	return {"ok": true, "kind": "conditional", "trigger": trig, "param": param, "mode": mode, "body": body}

# 从文字里抽第一个数字（支持 1 / 30% / 5.5 ✓）返回 null = 没有数字
static func _extract_num(s: String) -> Variant:
	var cur := ""
	for i in range(s.length()):
		var c := s.substr(i, 1)
		if (c >= "0" and c <= "9") or c == ".":
			cur += c
		elif cur != "":
			break
	if cur == "" or not cur.is_valid_float():
		return null
	return float(cur)

# 效果子句 → 资源（属性效果 ✓ 或 金币动作 ✓）
static func _build_clause_effect(body: String) -> Dictionary:
	var b := body.strip_edges()
	# 【批 34-Q】计数器 ✓（`每回合荣光+1` → 条件动作 ✓）
	var ct2 := parse_counter_token(b)
	if ct2["ok"]:
		return {"ok": true, "res": ct2["res"]}
	# 【批 6.24】**刷新技能 CD** ✓（用户表：`技能命中后，有20%概率立即刷新技能CD（内置CD 3s）` ✓）
	#   返回 chance / cooldown 两个**附加字段** ✓ —— 由调用方 `_build` 设到 `ConditionalEffect` 上 ✓
	if b.find("刷新技能CD") >= 0 or b.find("刷新CD") >= 0 or b.find("重置技能CD") >= 0:
		var rc := ResetCooldownEffect.new()
		rc.description = b
		var out := {"ok": true, "res": rc}
		var ch_re := RegEx.create_from_string("([0-9.]+)\\s*%\\s*概率")
		var ch_m := ch_re.search(b)
		if ch_m != null:
			out["chance"] = float(ch_m.get_string(1)) * 0.01
		var cd_re := RegEx.create_from_string("内置\\s*CD\\s*([0-9.]+)\\s*s")
		var cd_m := cd_re.search(b)
		if cd_m != null:
			out["cooldown"] = float(cd_m.get_string(1))
		return out
	# 金币：`金币+10` / `加金币10` / `金币10` ✓
	if b.find("金币") >= 0:
		var n : Variant = _extract_num(b)
		if n == null:
			return {"ok": false, "reason": "金币缺数值"}
		var ge := GoldEffect.new()
		ge.gold_mode = GoldEffect.GoldMode.FLAT
		ge.gold_amount = int(n)
		ge.description = b
		return {"ok": true, "res": ge}
	var pr := parse_effect_token(b)
	if not pr["ok"]:
		return pr
	if String(pr["kind"]) != "stat":
		return {"ok": false, "reason": "触发后的效果只支持属性加成 / 金币"}
	var se := StatModifierEffect.new()
	se.stat_type = int(pr["stat"])
	se.value_type = int(pr["value_type"])
	se.value = float(pr["value"])
	se.apply_to_base = bool(pr["to_base"])
	se.pool = StatModifierEffect.ValuePool.BASE if bool(pr["to_base"]) else StatModifierEffect.ValuePool.BONUS
	se.per_layer_value = float(pr.get("per_layer", 0.0))   # 【批 34-K】层数 ✓
	se.description = b
	return {"ok": true, "res": se}

# ================= 【批 34-F】「解锁条件」文字 → UnlockRule ================
#   用户表里的写法是**自然语言** ✓ 这里是唯一翻译入口 ✓
#   返回 {ok: bool, rule: UnlockRule, reason: String} ✓（ok=false 也**保留 rule.text** ✓ 进待补清单 ✓）
#   name_to_id：表内「名称 → id」✓ 用来把「获得初出茅庐后」翻成 "chuchumaolu" ✓
static func parse_unlock_condition(text: String, name_to_id: Dictionary = {}) -> Dictionary:
	var t := text.strip_edges()
	var rule := UnlockRule.new()
	rule.text = t
	if t == "":
		rule.kind = UnlockRule.Kind.UNDECIDED
		return {"ok": false, "rule": rule, "reason": "解锁条件为空（未定 → 不进池 ✓）"}
	# 1. 开局
	if t.find("开局") >= 0:
		rule.kind = UnlockRule.Kind.START
		return {"ok": true, "rule": rule}
	# 2. 集齐一套 ✓（【批 34-S】用**短名前缀**匹配 ✗ 不能要求全名 ✗ —— 原文写「青龙白虎朱雀玄武」✓
	#    而卡片全名是「青龙破云腾龙掌」✓ → 前缀匹配 ✓）
	if t.find("集齐") >= 0:
		rule.kind = UnlockRule.Kind.COLLECT_SET
		var set_ids: Array[String] = []
		for nm in name_to_id.keys():
			var full := String(nm)
			if full.length() >= 2:
				var pre := full.substr(0, 2)
				if t.find(pre) >= 0:
					var cid := String(name_to_id[nm])
					if not set_ids.has(cid):
						set_ids.append(cid)
		rule.card_ids = set_ids
		if set_ids.size() >= 2:
			return {"ok": true, "rule": rule}
		return {"ok": false, "rule": rule, "reason": "集齐类：只找到 %d 张（至少要 2 张 ✓ 检查卡名前缀 ✓）" % set_ids.size()}
	# 3. 直接获得 + 替换
	if t.find("直接获得") >= 0:
		rule.kind = UnlockRule.Kind.DIRECT_GRANT
		rule.card_ids = _extract_card_ids(t, name_to_id)
		if rule.card_ids.is_empty():
			return {"ok": false, "rule": rule, "reason": "直接获得：找不到前置卡名字"}
		return {"ok": true, "rule": rule}
	# 4. 满层后概率替换（保留）
	if t.find("满层") >= 0:
		rule.kind = UnlockRule.Kind.UPGRADE_ON_EVENT
		rule.chance = _pct_of(t) / 100.0
		rule.card_ids = _extract_card_ids(t, name_to_id)
		if rule.card_ids.is_empty():
			return {"ok": false, "rule": rule, "reason": "满层替换：找不到前置卡名字"}
		if rule.chance <= 0.0:
			return {"ok": false, "rule": rule, "reason": "满层替换：没找到百分比"}
		return {"ok": true, "rule": rule}
	# 5. 连胜
	if t.find("战胜胜利") >= 0 or t.find("连胜") >= 0:
		rule.kind = UnlockRule.Kind.WIN_STREAK
		rule.threshold = int(_num_after(t, "战胜胜利")) if t.find("战胜胜利") >= 0 else int(_num_after(t, "连胜"))
		rule.card_ids = _extract_card_ids(t, name_to_id)
		return {"ok": rule.threshold > 0, "rule": rule, "reason": "" if rule.threshold > 0 else "连胜：找不到回合数"}
	# 6. 计数器阈值（旧部 / 荣光 / 武道造诣 …）
	if t.find("计数") >= 0:
		rule.kind = UnlockRule.Kind.COUNTER_THRESHOLD
		for cname in ["旧部", "荣光", "武道造诣", "修炼"]:
			if t.find(cname) >= 0:
				rule.counter_name = cname
				break
		rule.threshold = int(_num_after(t, "大于等于")) if t.find("大于等于") >= 0 else int(_num_after(t, "≥"))
		if rule.counter_name == "" or rule.threshold <= 0:
			return {"ok": false, "rule": rule, "reason": "计数阈值：没认出计数器名或阈值"}
		return {"ok": true, "rule": rule}
	# 7. 获得某卡时，检测是否拥有另一张
	if t.find("检测是否拥有") >= 0:
		rule.kind = UnlockRule.Kind.OWNED_IF_ACQUIRE
		rule.card_ids = _extract_card_ids(t, name_to_id)
		if rule.card_ids.size() < 2:
			return {"ok": false, "rule": rule, "reason": "条件拥有：需要两张卡的名字"}
		return {"ok": true, "rule": rule}
	# 8. 获得 X 后 加入池（含「其中之一」→ 任一 ✓）
	if t.begins_with("获得") and (t.find("加入天赋池") >= 0 or t.find("加入卡池") >= 0 or t.find("加入天赋池") >= 0):
		rule.kind = UnlockRule.Kind.AFTER_CARD
		rule.card_ids = _extract_card_ids(t, name_to_id)
		# 带百分比 → 一次性概率（前置可能是**分类**「任意一本武学秘籍」✓ 不一定是具体卡名 ✓）
		if _pct_of(t) > 0.0:
			rule.kind = UnlockRule.Kind.RNG_ONCE
			rule.chance = _pct_of(t) / 100.0
			rule.category_tag = _category_of(t)
			return {"ok": true, "rule": rule}
		if rule.card_ids.is_empty():
			return {"ok": false, "rule": rule, "reason": "前置卡：找不到卡名字"}
		return {"ok": true, "rule": rule}
	# 9. 效果给（通过 XX 效果获得 / 根据 XX 决定 / 有概率获得 / 随机加入）
	if t.find("通过") >= 0 or t.find("效果获得") >= 0 or t.find("根据") >= 0 \
		or t.find("有概率获得") >= 0 or t.find("随机加入") >= 0 or t.find("随机获得") >= 0:
		rule.kind = UnlockRule.Kind.GRANTED_BY_EFFECT
		rule.category_tag = _category_of(t)
		return {"ok": true, "rule": rule}
	return {"ok": false, "rule": rule, "reason": "未识别的写法（发给我 ✓ 我补规则 ✓）"}

# 从文字里抽第一个整数
static func _num_after(s: String, _key: String) -> float:
	return float(_first_num(s))

static func _first_num(s: String) -> int:
	var cur := ""
	for i in range(s.length()):
		var c := s.substr(i, 1)
		if (c >= "0" and c <= "9"):
			cur += c
		elif cur != "":
			break
	return int(cur) if cur != "" else 0

# 抽百分比数字（`20%` → 20.0 ✓；没有 → 0.0）
static func _pct_of(s: String) -> float:
	var idx := s.find("%")
	if idx <= 0:
		return 0.0
	var j := idx - 1
	var cur := ""
	while j >= 0 and s.substr(j, 1).is_valid_int():
		cur = s.substr(j, 1) + cur
		j -= 1
	return float(cur) if cur != "" else 0.0

# 从文字里认「武学秘籍」这类分类标签
static func _category_of(s: String) -> String:
	for tag in ["武功秘籍", "武学秘籍", "绝世武学", "旧部"]:
		if s.find(tag) >= 0:
			return "武功秘籍" if tag != "旧部" else tag
	return ""

# 从文字里沾出已知卡名 → id 列表（长的优先 ✓ 防「灭门之祸」被「祸」之类截断）
static func _extract_card_ids(s: String, name_to_id: Dictionary) -> Array[String]:
	var out: Array[String] = []
	var names: Array = name_to_id.keys()
	names.sort_custom(func(a, b): return String(a).length() > String(b).length())
	var work := s
	for nm in names:
		if work.find(String(nm)) >= 0:
			out.append(String(name_to_id[nm]))
			work = work.replace(String(nm), "\u0000")
	return out

# ================= 【批 34-G】「获得卡」文字 → GrantCardEffect ================
#   用户的写法（全部来自真实表 ✓）：
#     `随机获得一本武功秘籍` ✓ / `额外获得两本武功，且必然是绝世武功` ✓ / `随机获得一张随机非入口的 sp 或 ex` ✓
#     `从队友已拥有的天赋里复制一张` ✓ / `获得一本未获得的随机武学` ✓ / `获得时天赋上限+1` ✓
#   ⚠️ 只认**获得/复制/拿到**语义 ✓ —— `获取后将问道长生加入卡池`（加入池 ✗ 不是发牌 ✗）不算 ✓
static func parse_grant_token(tok: String) -> Dictionary:
	var t := strip_label_prefix(tok)
	var has_gain: bool = t.find("获得") >= 0 or t.find("复制") >= 0 or t.find("拿到") >= 0
	if not has_gain:
		return {"ok": false, "reason": "不是获得卡类"}
	var eff := GrantCardEffect.new()
	eff.description = tok
	# ① 复制队友（**单机会自动退化为复制自己** ✓ 用户在效果说明里会写 ✓）
	if t.find("复制") >= 0:
		eff.source = GrantCardEffect.Source.OWNED_TEAM
		eff.count = 1
		eff.exclude_owned = false
		if t.find("天赋上限") >= 0:
			eff.talent_cap_bonus = 1
		return {"ok": true, "res": eff}
	# ② 天赋库随机获得
	eff.source = GrantCardEffect.Source.LIBRARY
	# 张数（两本 / 三本 / 一本）
	if t.find("两本") >= 0 or t.find("两个") >= 0 or t.find("2本") >= 0:
		eff.count = 2
	elif t.find("三本") >= 0 or t.find("3本") >= 0:
		eff.count = 3
	else:
		eff.count = 1
	# SP / EX 权重（破碎虚空 ✓）
	if (t.find("sp") >= 0 or t.find("SP") >= 0) and (t.find("ex") >= 0 or t.find("EX") >= 0):
		eff.rarity_mode = GrantCardEffect.RarityMode.WEIGHTED
		eff.sp_weight = 0.85
		eff.ex_weight = 0.15
		eff.exclude_entry = true
	# 非入口
	if t.find("非入口") >= 0:
		eff.exclude_entry = true
	# 「有概率获得绝世」只是结果说明，不能把普通秘籍排除。
	# 仅直接指定绝世、或「必然是绝世」等非概率分句设置名字过滤。
	for clause in t.replace(",", "，").replace("。", "，").split("，"):
		if clause.contains("概率") or clause.contains("几率") or clause.contains("机会"):
			continue
		if clause.contains("绝世"):
			eff.name_filter = "绝世"
			break
	# 武学 / 武功 → 词条过滤（表中词条 = 武功秘籍 ✓）
	if t.find("武功秘籍") >= 0 or t.find("武学秘籍") >= 0 or t.find("武功") >= 0 or t.find("武学") >= 0:
		eff.tag_filter = "武功秘籍"
	# 未获得 / 未拥有 → 排除已拥有
	if t.find("未获得") >= 0 or t.find("未拥有") >= 0:
		eff.exclude_owned = true
	# 天赋上限 +N
	if t.find("天赋上限") >= 0:
		eff.talent_cap_bonus = 1
	# 语义兜底：必须能看出「随机 / 额外 / 一本 / 两本」之类才算 ✓（防误判 ✓）
	var has_shape: bool = t.find("随机") >= 0 or t.find("额外") >= 0 or t.find("一本") >= 0 \
		or t.find("两本") >= 0 or t.find("三本") >= 0 or t.find("武功") >= 0 or t.find("武学") >= 0 \
		or t.find("sp") >= 0 or t.find("SP") >= 0
	if not has_shape:
		return {"ok": false, "reason": "获得类：没看出获得的是什么卡（写「备注」列 ✓ 我补规则 ✓）"}
	return {"ok": true, "res": eff}

# ================= 【批 34-P】「结算」类效果 ================
#   用户 2026-10-23 拍板 ✓：**「结算」= 波次结算时** ✓（不是你表里的别的时机 ✓）
#   写法 ✓：`结算金币+400` / `金币结算+500` / `结算攻击力+3%` / `结算全属性+2%` ✓
#   语义 ✓：每波结算时给一次 ✓ **可累计**（REPEAT 叠层 ✓ 不是一次性 ✗）
#   实现 ✓：转成条件效果（WAVE_CLEARED=3 + REPEAT=3 + param 0 ✓）+ 属性效果 / 金币动作 ✓
static func _parse_settle_token(tok: String) -> Dictionary:
	# 【批 6.15】统一走公共标签剥离 ✓（旧版只认**全角单层** ✗ → `断刃死卫：结算…` 掉待补 ✗）
	var t := strip_label_prefix(tok)
	# 【批 6.23】**结算的同义词** ✓（用户表实测 4 条 ✗ 都是同一个意思）
	#   `每过一波` / `每波` / `每回合` / `回合结算` / `波次结算` ✓ → 全部归一成「结算」✓ 再走原逻辑 ✓
	for _syn in ["每过一波", "每回合", "每波", "回合结算后", "回合结算", "波次结算后", "波次结算"]:
		if t.begins_with(_syn):
			t = "结算" + t.substr(_syn.length())
			break
	if t.find("结算") < 0:
		return {"ok": false}
	# 去掉「结算」二字 → 剩下的按普通效果解析 ✓（`金币结算+500` → `金币+500` ✓）
	var body := t.replace("结算", "").strip_edges()
	# 【批 6.22】**去掉开头的「每波 / 每回合」** ✗ —— 用户写法 `每波金币结算+500` ✓
	#   旧版剩下的是 `每波金币+500` ✗ → 金币分支 `begins_with("金币")` 认不出 ✗ → 掉待补 ✓
	for _w in ["每波", "每回合", "每次", "每"]:
		if body.begins_with(_w):
			body = body.substr(_w.length()).strip_edges()
			break
	if body == "":
		return {"ok": false, "reason": "「结算」后面没写内容"}
	var ce := ConditionalEffect.new()
	ce.mode = ConditionalEffect.Mode.REPEAT
	ce.trigger = EffectCondition.TriggerType.WAVE_CLEARED
	ce.trigger_param = 0.0
	# 金币 → 动作 ✓；其它 → 属性效果 ✓
	if body.find("金币") >= 0:
		var n : Variant = _extract_num(body)
		if n == null:
			return {"ok": false, "reason": "结算金币缺数值"}
		var ge := GoldEffect.new()
		ge.gold_mode = GoldEffect.GoldMode.FLAT
		ge.gold_amount = int(n)
		ge.description = tok
		ce.actions.append(ge)
		return {"ok": true, "res": ce}
	var pr := parse_effect_token(body)
	if not pr["ok"]:
		return {"ok": false, "reason": "结算后面认不出：" + String(pr["reason"])}
	if String(pr["kind"]) != "stat":
		return {"ok": false, "reason": "结算只支持属性 / 金币"}
	var se := StatModifierEffect.new()
	se.stat_type = int(pr["stat"])
	se.value_type = int(pr["value_type"])
	se.value = float(pr["value"])
	se.apply_to_base = bool(pr["to_base"])
	se.pool = StatModifierEffect.ValuePool.BASE if bool(pr["to_base"]) else StatModifierEffect.ValuePool.BONUS
	se.per_layer_value = float(pr.get("per_layer", 0.0))
	se.description = tok
	ce.effects.append(se)
	return {"ok": true, "res": ce}

# ================= 【批 34-Q】计数器效果 ================
#   用户表写法 ✓：`荣光+1` / `每回合旧部计数+1` / `每回合+1刷新次数` / `无限道基…`
#   ⚠️ 只认**已知计数器名** ✓（避免把普通散文误判成计数器 ✗）
const KNOWN_COUNTERS := ["荣光", "旧部", "武道造诣", "刷新次数", "修炼值"]

static func parse_counter_token(tok: String) -> Dictionary:
	var t := tok.strip_edges()
	if t.find("：") >= 0 and t.find("：") <= 12:
		t = t.substr(t.find("：") + 1).strip_edges()
	for cname in KNOWN_COUNTERS:
		if t.find(String(cname)) >= 0:
			var n : Variant = _extract_num(t)
			if n == null:
				return {"ok": false, "reason": "计数器缺数值"}
			var eff := AddCounterEffect.new()
			eff.counter_name = String(cname)
			eff.amount = int(n)
			eff.description = tok
			return {"ok": true, "res": eff}
	return {"ok": false, "reason": "不是计数器"}

# ================= 【批 34-U】「受到伤害时，…，持续N秒」→ 临时 buff ================
#   用户规则 ✓（2026-10-23）：触发=受到伤害 ✓ 重复触发**刷新时间** ✓ **每效果独立冷却** ✓
#   例：`百邪不侵：受到伤害时，临时增加25%全属性，持续9秒。` ✓
#       `滑不溜秋：闪避率+15%，受到暴击时必定闪避一次（内置CD5s）` → 只认前半（后半需要受暴击机制 ✗）
static func _parse_damage_taken_token(tok: String) -> Dictionary:
	var t := tok.strip_edges()
	if t.find("：") >= 0 and t.find("：") <= 12:
		t = t.substr(t.find("：") + 1).strip_edges()
	if t.find("受到伤害时") < 0:
		return {"ok": false}
	var rest := t.substr(t.find("受到伤害时") + "受到伤害时".length()).strip_edges()
	if rest.begins_with("，") or rest.begins_with(","):
		rest = rest.substr(1).strip_edges()
	# 持续时间 ✓（`持续9秒` / `持续 9 秒` ✓）
	var dur := 0.0
	var dur_i := rest.find("持续")
	if dur_i >= 0:
		var dnum : Variant = _extract_num(rest.substr(dur_i + 2))
		if dnum != null:
			dur = float(dnum)
		# 从效果文本里去掉「持续N秒。」✓
		var end_i := rest.find("秒", dur_i)
		if end_i >= 0:
			rest = rest.substr(0, dur_i) + rest.substr(end_i + 1)
	# 冷却 ✓（`（内置CD5s）` ✓）
	var cd := 0.0
	var cd_i := rest.find("内置CD")
	if cd_i < 0:
		cd_i = rest.find("内置 CD")
	if cd_i >= 0:
		var cnum : Variant = _extract_num(rest.substr(cd_i + 4))
		if cnum != null:
			cd = float(cnum)
	# 去「临时增加 / 临时」前缀 ✓
	rest = rest.replace("临时增加", "").replace("临时", "").strip_edges()
	rest = rest.replace("。", "").replace("（内置CD5s）", "").replace("（内置CD 3s）", "").strip_edges()
	if rest == "":
		return {"ok": false, "reason": "受伤触发：没写效果"}
	var pr := parse_effect_token(rest)
	if not pr["ok"]:
		return {"ok": false, "reason": "受伤触发后面认不出：" + String(pr["reason"])}
	if String(pr["kind"]) != "stat":
		return {"ok": false, "reason": "受伤触发只支持属性效果"}
	var se := StatModifierEffect.new()
	se.stat_type = int(pr["stat"])
	se.value_type = int(pr["value_type"])
	se.value = float(pr["value"])
	se.apply_to_base = bool(pr["to_base"])
	se.pool = StatModifierEffect.ValuePool.BASE if bool(pr["to_base"]) else StatModifierEffect.ValuePool.BONUS
	se.description = tok
	var ce := ConditionalEffect.new()
	ce.trigger = EffectCondition.TriggerType.DAMAGE_TAKEN
	ce.trigger_param = 0.0
	ce.mode = ConditionalEffect.Mode.REPEAT
	ce.buff_duration = dur if dur > 0.0 else 9.0   # 没写持续 → 默认 9 秒 ✓
	ce.cooldown = cd
	ce.effects.append(se)
	return {"ok": true, "res": ce}
