# scripts/effects/summon_effect.gd
# 召唤效果（第十四刀）：释放技能时**生成几个单位**（复用现有 Enemy / Soldier 实体，不造平行实体）。
#
# 【数据】`unit_data` 引用一份现成白板（EnemyData / SoldierData）——
#   **阵营由白板说了算**（召唤 EnemyData → ENEMY；召唤 SoldierData → FRIENDLY），不在运行时改阵营，
#   这样「数据里的 faction」与「节点上的状态」永远一致。
# 【生成顺序】与 SpawnGate / Base 同款：**先塞数据 → 再进树 → 最后摆位置** ——
#   因为各单位的 `_ready` 会立刻算属性 / 进组，数据晚了就会算出空白板。
# 【数量】base_count + count_per_level × (等级−1)（例：2 / 3 / 4 / 5）。
# 【质量】把白板 `duplicate()` 一份，按 `1 + power_per_level × (等级−1)` 放大 **max_hp / attack / defense** 三项，
#   **不动移速与射程**（那会改行为，体验与测试都更不可控）；原 .tres 一个字不动。
# 【波次】召唤物**不进** `WaveManager._wave_enemies`（那里面只装 `spawn_wave()` 返回的怪）→
#   它不参与「本波清空」判定、也不会在清波时被清掉 → **会赖到下一波**（已写进 HANDOFF 缺口）。
class_name SummonEffect
extends ActionEffect

const ENEMY_SCENE := "res://scenes/enemies/enemy.tscn"
const SOLDIER_SCENE := "res://scenes/units/soldier.tscn"

@export var unit_data: UnitData                # 引用一份现成白板（EnemyData / SoldierData）
@export var spawn_scene: PackedScene           # 留空 → 按数据类型推断（EnemyData → enemy.tscn）
@export var base_count: int = 2                # 1 级数量
@export var count_per_level: int = 1           # 每级多几只
@export var spawn_radius: float = 48.0         # 围绕施法者圆形散开的半径
@export var power_per_level: float = 0.25      # 质量：白板数值 ×（1 + 0.25×(等级−1)）

func count_for_level(level: int) -> int:
	return maxi(0, base_count + count_per_level * maxi(0, level - 1))

func power_for_level(level: int) -> float:
	return 1.0 + power_per_level * float(maxi(0, level - 1))

# 该等级用的白板：1 级直接用原对象；更高等级复制一份再放大三项数值。
func data_for_level(level: int) -> UnitData:
	if unit_data == null:
		return null
	var k := power_for_level(level)
	if is_equal_approx(k, 1.0):
		return unit_data                 # 1 级不复制：没有改动就没有必要（也避免白白多一份资源）
	var d: UnitData = unit_data.duplicate()
	d.max_hp = d.max_hp * k
	d.attack = d.attack * k
	d.defense = d.defense * k
	return d

# 施法者的归属玩家。**英雄的 owner 在灵魂上**（`hero_progress.owner_peer_id`），节点本身没有这个字段；
# 塔 / 兵 / 基地这类直接有 `owner_peer_id`。两处都要问，否则召唤物会认成 0 号玩家（Z19 首跑就是这么挂的）。
func owner_of(caster) -> int:
	if caster == null or not is_instance_valid(caster):
		return 0
	var direct = caster.get("owner_peer_id")
	if direct != null:
		return int(direct)
	var prog = caster.get("hero_progress")
	if prog != null:
		return int(prog.owner_peer_id)
	return 0

func scene_for(data: UnitData) -> PackedScene:
	if spawn_scene != null:
		return spawn_scene
	return load(ENEMY_SCENE if data is EnemyData else SOLDIER_SCENE)

func execute(ctx: Dictionary) -> Dictionary:
	var caster = ctx.get("caster")
	var level: int = int(ctx.get("level", 1))
	var data := data_for_level(level)
	if caster == null or not is_instance_valid(caster) or data == null:
		return {"ok": false, "reason": "no_data"}
	var scene := scene_for(data)
	if scene == null:
		return {"ok": false, "reason": "no_scene"}
	# 生成在施法者的父节点下（与 SpawnGate 用 get_parent() 同款分工：单位不挂在单位身上）
	var parent: Node = caster.get_parent()
	if parent == null:
		return {"ok": false, "reason": "no_parent"}
	var n := count_for_level(level)
	var out: Array = []
	var owner_peer: int = owner_of(caster)
	for i in range(n):
		var u = scene.instantiate()
		# ① 先塞数据（_ready 会立刻算属性 / 进组 / 视觉）
		if data is EnemyData:
			u.enemy_data = data
		else:
			u.soldier_data = data
			u.owner_peer_id = owner_peer     # 兵认归属；怪没有 owner 概念（其 context 用 -1）
		# ② 再进树
		parent.add_child(u)
		# ③ 最后摆位置（父节点不一定在原点 —— 与 SpawnGate / Base 同一条注释）
		var ang: float = TAU * float(i) / float(maxi(1, n))
		u.global_position = (caster as Node2D).global_position + Vector2.from_angle(ang) * spawn_radius
		out.append(u)
	return {"ok": out.size() > 0, "count": out.size(), "units": out, "level": level,
		"power": power_for_level(level), "data_id": data.id}
