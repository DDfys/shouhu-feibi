# tests/fake_victim.gd
# 自检专用的「最小受击方」：只提供伤害层与容器需要的那几个接口。
#   【为什么不用真敌人场景】Z131 首版就是拿临时敌人场景跑三击 → 崩 ✓（原因没查到 ✓）。
#   用这个零场景依赖 ✓ 也不会牵连别的段 ✓。
extends Node2D

var current_hp: float = 999999.0
var max_hp: float = 999999.0
var defense: float = 0.0
var active_effects: Dictionary = {}
var alive_time: float = 0.0
var _data: EnemyData = null

func setup(d: EnemyData) -> void:
	_data = d

func unit_data() -> UnitData:
	return _data

func unit_owner_id() -> int:
	return 1

func hp_ratio() -> float:
	return 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)

func take_damage(amount: float, _source = null, _is_crit: bool = false) -> void:
	current_hp = maxf(0.0, current_hp - amount)

func recalculate_stats() -> void:
	pass
