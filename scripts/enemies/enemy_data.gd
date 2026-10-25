# scripts/enemies/enemy_data.gd
# 怪物专属模板：在 UnitData 的通用白板之上，补上层级、掉落、行为开关与 Boss 机制。
# 与 HeroData extends UnitData 同构 —— 复用白板（max_hp / attack / defense /
# move_speed / attack_speed / attack_range / model_scene / icon），只加怪物自己的字段。
#
# 【阵营与类型正交：怪物 = faction ENEMY + 真实 unit_type】
#   UnitType（HERO / SOLDIER / TOWER / BASE）表达的是**职能**，阵营由 `UnitData.faction` 表达，
#   两者正交 —— **UnitType 里永远不会有 ENEMY**（CardEffect.target_type 引用它，
#   一旦加进去就等于给卡牌开了「作用于敌方」的口子）。
#   ⚠️ 所以怪物的 `unit_type` **填它的真实类型**（小兵型怪 = SOLDIER，Boss 也是 SOLDIER）——
#     它不再是无意义字段：`target_type = SOLDIER` 的效果对怪物**成立**，这是设计要的；
#     「不能作用于敌方」这件事**由数据来源保证**（怪物没有天赋格、卡只发给玩家），
#     而不是靠一个哨兵值把它过滤掉。
#
# 【怪物接入属性层（第十二刀）：第三条消费者路径】
#   英雄 / 兵塔 / 怪物三条路径的分工见 ARCHITECTURE §十三。怪物这一条的特点：
#     · **没有天赋格、没有等级、没有台账** —— 它的效果只来自三处：
#         `passive_effects`（无条件，出厂被动）+ `conditional_effects`（条件满足后生效）
#         + 运行时 `active_effects` 容器（上面两类触发后都写进容器，与其它单位同一套）。
#     · 词缀**不再是独立资源类**：它就是 `affix_pool` 里的**无条件 `CardEffect`**，
#       生成时按 `random_affix_count` 随机抽 N 条，塞进本单位的出厂被动。
#     · 怪物**不写 HeroProgress 台账、不吃玩家的天赋格**（这两条没变过）。
#   历史：第一~十一刀写的是「怪物永不进 StatBlock」；第十二刀（旧方案）先反转成「进，但用哨兵隔离」，
#   第十二刀（本方案）最终定为「进，且填真实 unit_type」—— 一个单位框架里**没有 Boss 专属机制**，
#   阶段 / 狂暴 / 限时全都是数据（`conditional_effects`）而不是代码（见 ARCHITECTURE §十七）。
class_name EnemyData
extends UnitData

# 层级：普通 / 精英 / Boss。
# 独立枚举，不塞进 UnitType —— 理由见文件头（职能 vs 阵营）。
enum EnemyTier {
	NORMAL,  # 普通怪
	ELITE,   # 精英怪
	BOSS     # Boss：第 10 波第一个，之后每 5 波一次（15 / 20 / 25 / 30）
}

# 怪物层级。决定掉落、数值档位与是否走 Boss 流程。
@export var tier: EnemyTier = EnemyTier.NORMAL

@export_group("掉落")
# 掉落金币的**基础值**，不是最终掉落。
#   实际掉落 = gold_drop × 元规则倍率（元规则属战斗 / 结算层，尚未实现）。
# 参考 DESIGN「四.1 经济」：击杀普通怪 10 金币，Boss 3000 金币。
@export var gold_drop: int = 10

# 击杀给击杀者的经验。与 gold_drop 对称，同样**未接元规则倍率**（那是结算层，尚未实现）。
# 参考曲线：1→2 级需要 xp_base × 1^1.5 = 100 经验，所以普通怪 40 ≈ 2.5 只升一级。
@export var exp_drop: int = 40

@export_group("行为")
# 仇恨半径：**行军路上「撞见」敌人的距离**。进入这个范围才转攻；出了 leash 就放掉、继续行军。
#
# 【设计】DESIGN §四.2：怪物有**固定路线**，出生时就分配好「攻击哪个玩家的基地」；
#   **途中遇到任何敌方单位都打**。所以：
#     · 基地是【行军目的地】，不是「仇恨候选」—— 它**不受这个半径限制**
#     · 这个半径只管「路上撞见谁」→ 取值就该是视野 / 反应距离，不是半个屏幕
#   早先版本用一个 1200 的大罩子把英雄圈进来（为了让基地挨得到打），那是**反的**：
#   怪会隔着大半个屏幕丢下路线去追人。现在改成行军模型，半径回到 400。
# 【站位/停距】（第十六刀收尾批 ✓ 拆掉速查表里那条【仍未拆干净】）
#   「站位/停距」是**走位**参数，「攻击射程」是**能不能打到**参数 —— 老代码把两者当同一件事 ✓
#   结果是「射程越远的怪停得越远」✗。这里的语义：
#     0（默认）= 沿用旧行为：停距 = max(arrive_radius, 攻击射程) ✓ **逐字不变** ✓
#     >0       = 用这个值当停距（远程怪可以「站近打远」✓ 或「站远打近」✓ 都由数据说 ✓）
@export var standing_distance: float = 0.0

@export var aggro_radius: float = 400.0
# 脱战半径：已经锁定的目标跑出这个距离就**放掉**，回去继续行军。
# 比 aggro_radius 大一点，避免目标在边界上来回抖动导致反复切目标。
@export var leash_radius: float = 600.0
# 飞行：**排他单值** —— 一个怪物要么飞要么不飞，所以用 bool，不用标签。
# 飞行是影响索敌与碰撞的硬开关（地面单位打不到空中）。
@export var is_flying: bool = false
# 可叠加、可扩展的行为标签，自由命名（如 "split_on_death" / "shielded" / "summoner"）。
# 注意：「近战 / 远程」**不进标签** —— 已经由 UnitData.attack_range 表达，
# 再记一份就会出现两个真相来源。
@export var tags: Array[StringName] = []

@export_group("战斗机制（通用：任何单位都能配，不是 Boss 专属）")
# 【Boss 是什么】Boss = 一份填了 `faction = ENEMY` + `tier = BOSS` + 若干 `conditional_effects`
#   的 EnemyData。**没有 BossPhase / AffixData 之类的专属资源类，也没有专属代码**（ARCHITECTURE §十七）。
#   阶段 / 残血狂暴 / 限时强化三件事的写法完全一样：一条 `ConditionalEffect`（阈值 + 一组效果）。

# ---------- 词缀（= 无条件 CardEffect 池）----------
# 词缀**不是独立资源类**：它就是一组普通的 `CardEffect`（加血 / 加攻 / 加防 / 加攻速 …）。
# 生成时按 `random_affix_count` 从本池**随机抽 N 条**塞进本单位的出厂被动
#（uid = `<id>.affix.<序号>`，所以不同词缀各自分桶、互不干扰）。
# 手填的固定词缀直接写在 `passive_effects` 里，不要重复塞进本池。
@export var affix_pool: Array[CardEffect] = []
# 随机抽几条。**默认 0 = 不启用** —— 非 0 默认值会让**所有**用这份白板的怪（包括普通小怪）
# 都被随机强化，「普通怪不受战斗机制影响」当场失效。要随机的白板（Boss）自己填。
@export var random_affix_count: int = 0
