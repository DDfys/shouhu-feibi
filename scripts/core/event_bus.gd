# scripts/core/event_bus.gd
extends Node

# 经济相关
signal gold_changed(new_amount: int)
# （gold_spent 已删 ✓ 2026-10-25 信号审计：只发不收 ✓ 消费方用 gold_changed 就够了 ✓）

# 抽卡相关
signal card_drawn(card_data: Resource)
signal talent_slot_updated(cards: Array)

# 波次相关
signal wave_started(wave_index: int)
signal wave_cleared(wave_index: int)      # 补 wave_index：HUD 与结算都要用
signal wave_prep_tick(seconds_left: float)  # 准备阶段每秒一次（HUD 倒计时）
# （base_hp_changed 已删 ✓ 2026-10-25 信号审计：基地无敌出兵点后 HUD 处理器已空转 ✓ 批 5 计划落地 ✓）
# ---------- 【批 1 · 新战斗流程】玩家生命值 / 回合失败 ----------
signal player_hp_changed(peer_id: int, hp: int)          # 玩家生命值变化 ✓（UI 血条 ✓）
signal round_failed(wave_index: int, cause: String)      # 回合失败 ✓（【只发未接·2026-10-25 审计】HUD/结算将来订阅 ✓ 暂无消费者 ✓）

# 战斗相关
# 只传易失信息（金币、位置）；需要怪物数据（id / tier 等）请从死亡节点当场取。
# 【第七刀改签名】**一个死亡信号带全信息** —— 金币、经验、位置都在这里。
#   将来的击杀计数、掉落物也往这里加，不要再开第二个死亡信号。
#   经验的分发由 GameManager 订阅时做（范围 1200 内英雄全额），enemy.gd 不碰 GameManager。
signal enemy_died(gold_drop: int, exp_drop: int, position: Vector2)

# 经验与升级
# 经验值变化（不一定升级）。面板靠它刷经验条。
signal hero_exp_changed(hero_progress: HeroProgress)

# 建造（第九刀）
# 放置模式开关：build_id 非空 = 进入某种塔的放置模式；"" = 退出（右键 / Esc / 再次点按钮）。
# 消费者：建造面板（高亮按钮 + 提示行）、自检。**世界输入不走这个信号** —— 输入由
# SelectionController 收口后直接转调 BuildManager 的 API（同步查询，不必绕一圈信号）。
signal build_mode_changed(build_id: String)
# 建造成功：塔已经生成。将来的提示 / 音效 / 统计订阅它，不要在 UI 里轮询场景树。
signal tower_built(tower_data: Resource, position: Vector2)
# 【塔升级 / 拆除】（第十六刀批 3）—— 【只发未接·2026-10-25 审计】暂无消费者 ✓ 将来日志/HUD 提示订阅它 ✓
signal tower_upgraded(tower_data: Resource, cost: int, position: Vector2)
signal tower_sold(tower_data: Resource, refund: int, position: Vector2)

# 生产（第十一刀）
# 兵入队 / 兵出厂。消费者：建造与生产面板（刷队列显示）、自检。
# 不新增「生产完成」之类的第二个信号 —— 兵的到场就是 soldier_spawned，面板自己读一次队列。
signal soldier_queued(soldier_data: Resource)
signal soldier_spawned(soldier: Node2D)

# Boss（第十一刀）
# 出场 / 掉血 / 死亡。HUD 的 Boss 血条订阅这三个 ——
# 它**不轮询场景树、也不去 get_node 抓怪**；boss_hp_changed 只在整数位变化时发（与 base_hp_changed 同款防刷屏）。
signal boss_spawned(boss: Node2D)
signal boss_hp_changed(boss: Node2D, current: float, max_hp: float)
signal boss_died(boss: Node2D)

# 选择与操作
# 选中集合变化。UI（属性面板）订阅它，不要去 get_node 抓 SelectionController。
signal selection_changed(units: Array)

# 英雄与基地
signal hero_died()   # 【只发未接·2026-10-25 审计】死亡处理走 hero_states.on_hero_died 直调 ✓ 信号留给将来 UI ✓
# （base_destroyed 已删 ✓ 2026-10-25 信号审计：零引用 ✓ 由 player_base_destroyed(peer_id) 取代 ✓）
signal player_base_destroyed(peer_id: int)

# 英雄进度与状态机
signal hero_leveled_up(hero_progress)
signal hero_state_changed(hero_id: int, new_state: int)
# （hero_revived_by_ally 已删 ✓ 2026-10-25 信号审计：零引用 ✓）
signal revive_ability_gained()   # 【半成品·只连不发·2026-10-25 审计】救援复活功能未做 ✓（hero_state_tracker 订阅着 ✓）

# ---------- 技能（第十三刀 · 批 2）----------
# 技能栏靠这几个信号刷新（不在回调里抓场景树）。冷却的**数值**由技能栏每帧从技能书读 ——
# 它是连续变化的值，做成每秒信号反而更差（对照 wave_prep_tick 是「每秒一次」的倒计时场景）。
# ---------- 变身（第十四刀批 2B）----------
# **第一参是 HeroProgress.instance_id**（每个灵魂唯一、换身体不变），与 hero_state_changed 同口径 ——
# 第八刀踩过的坑：用 owner_peer_id 时同一玩家的多个英雄会串。
signal hero_form_changed(hero_id: int, form_id: String, is_permanent: bool)

signal skill_cast(hero_id: int, slot: int, skill_id: String)            # 成功释放（UI 反馈用）
signal skill_learned(hero_id: int, slot: int, skill_id: String, level: int)
signal skill_cooldown_changed(hero_id: int, slot: int, remain: float, total: float)   # 【只发未接·2026-10-25 审计】释放那一刻发一次 ✓
signal skill_points_changed(hero_id: int, points: int)

# 对局结束
# ---------- UI 编辑模式（方案 C：玩家自定义面板位置与大小）----------
# 顶栏「设置」按钮发出 ✓ 编辑层监听 ✓（信号只负责「发生了」✓ 谁开谁关由监听方决定 ✓）
signal ui_edit_mode_requested(open: bool)

# 大界面（天赋页 / 抽卡 5 选 1）开关：它们盖住大半屏 ✓ →
# 属性面板与技能·指令区在这期间**折叠**（隐藏 ✓），关闭后恢复 ✓（用户拍板 U9 ✓）
signal ui_overlay_state_changed(kind: String, open: bool)

# 【解耦 · 2026-10-25】「打开/关闭某个大界面」的**请求**信号 ✓ —— 请求方（T 键 / 按钮）只发面板名 ✗
#   不再点对点直连目标面板的 visible ✗（谁开谁关由面板自己决定 ✓ 与 state_changed 的「广播事实」配对 ✓）
signal ui_overlay_toggle_requested(panel: String)

signal game_over()   # 【两个合法 emit 点 ✓ 2026-10-25 审计】① RoundDirector.check_game_over（玩家血归零 ✓ 2026-10-25 从 game_manager 拆出 ✓）② hero_state_tracker 救援窗口超时（无基地→全员等待 ✓ S 系测试覆盖 ✓）—— 不是重复发射 ✗
signal game_victory()
