# scripts/skills/unit_skills.gd
# 【与 UnitStats 同构】「**任何单位都能有技能**」的通用持有者（第十五刀 U2-改：war3 式命令卡）。
#
# 【为什么需要它】塔 / 兵 / 基地的白板本来就有 `skills` 字段，但只有英雄和怪接了技能书 ✗
#   → 那三种单位的 skills 是**死的**。war3 里任何单位都能有技能（建筑有、小兵有、怪也有），
#   所以这里把「技能书」抽成和 `UnitStats` 一样的**通用能力**：谁需要谁挂一个 ✓
#
# 【和英雄的关系 —— 不是两套机制】英雄在「有技能书」之上还多三层：技能点 / 学习升级 / 变身重建技能集。
#   那是英雄独有的输入，所以英雄不用本类（它的 `_skill_book` 就是这条通用能力的特化 ✓）。
#   这与 `unit_stats.gd` 的文件头注释是**同一个模式**：兵塔用 `UnitStats`，英雄在它之上多「等级 + 成长台账」✓
class_name UnitSkills
extends RefCounted

const AUTO_CAST_INTERVAL := 0.25

var holder: Node2D = null
var book: SkillBook = null
var _auto_acc := 0.0

# innate=true → 白板上的技能**天生会**（没有技能点、也没有学习 UI 的单位：怪 / 塔 / 兵 / 基地）✓
func setup(p_holder: Node2D, data: UnitData, innate: bool = true) -> void:
	holder = p_holder
	book = null
	if data == null or data.skills.is_empty():
		return
	book = SkillBook.new()
	book.setup(holder, data.skills)
	if innate:
		book.learn_all_innate()

# 每帧：推进冷却 + 自动施放（只有白板打开 `auto_cast_skills` 才自动放，且只放 SELF 类 ✓）
func tick(delta: float, data: UnitData) -> void:
	if book == null:
		return
	book.tick(delta)
	if data == null or not data.auto_cast_skills:
		return
	_auto_acc += delta
	if _auto_acc < AUTO_CAST_INTERVAL:
		return
	_auto_acc = 0.0
	for i in range(SkillData.SLOT_COUNT):
		var sk: SkillData = book.skill_in_slot(i)
		if sk == null or sk.target_mode != SkillData.TargetMode.SELF:
			continue
		if book.can_cast(i):
			book.cast_slot(i)
			return

# 死亡 / 离场：把写出去的 skill:* 全撤掉（和光环一样，不能留残留）✓
func clear_all() -> void:
	if book != null:
		book.clear_all()

func has_skills() -> bool:
	return book != null and not book.skills.is_empty()
