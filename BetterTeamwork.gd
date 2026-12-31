extends Node
## BetterTeamwork（配合喊话）0.2.0
## 兼容《赛博排球》0.73.1 与 0.73.2（离线 + 联机均由 0.73.2 恢复源工程实测；0.73.1 实测离线）。
## 《赛博排球》原版人机二触“传/扣”预告：
##   二触前约 0.3 秒，在将要触球的 AI 队友头顶用原版快捷气泡喊出：
##     扣球 -> “我来”     传球/垫传/高传 -> “进攻”
## 0.2.0 起支持联机（两种角色）：
##   ① 权威端（房主/主机，ServerProcessor.is_authority_packing()）：正常预测；给 AI 写气泡时把原版
##      player_message.should_sync_message 置 true，由原版 ServerProcessor 的可靠包把 msg（文字 + 颜色）带给全房间。
##      默认只喊房主自己队伍（online_mode: own）；all=两队都喊（观战/直播）；off=联机关闭。
##   ② 非房主客户端且房主没装/没发同步时：本地回退预测（online_client_fallback，默认开）——用同步来的球/球员状态
##      给自己队伍的远端 AI 做同一套 0.3 秒预测，只在本机显示（should_sync_message 恒 false，不发任何网络包）。
##      一旦收到房主同步来的本队 AI 喊话（远端 AI 的 player_message.should_sync_message==true），立即锁存暂停本地
##      回退（本局不再生成），并把被同步接管的气泡交还原版 tween；新开一局/重连/重载后重置。
## 离线行为与 0.1.x 完全相同：只写原版 PlayerMessage 气泡（文本/颜色/透明度），should_sync_message 恒为 false，
## 不发网络包、不改 AI 字段/球/速度/冷却/随机数。
## 详见 README.md。

signal callout_emitted(info: Dictionary)

const MOD_TAG := "[BetterTeamwork]"
const VERSION := "0.2.0"
const MAX_MESSAGE_LENGTH := 5
const DEFAULT_ONLINE_MODE := "own"   # 权威端：own=只喊自己队伍；all=两队都喊（观战/直播）；off=联机关闭。客户端：off=关闭本地回退
const DEFAULT_CLIENT_FALLBACK := true  # 非房主客户端本地回退预测（只在本机显示）

const DEFAULT_MSG_SPIKE := "我来"
const DEFAULT_MSG_PASS := "进攻"
# 原版 FastMessageBox 的颜色：我来 = Color(0.57254905, 1, 1, 1)；进攻 = Color(1, 0, 0, 1)
const COLOR_SPIKE := Color(0.57254905, 1, 1, 1)
const COLOR_PASS := Color(1, 0, 0, 1)

# ---- 触发参数（0.3s = 18 帧 @60Hz，物理帧即 1/60 真实秒）----
const DEFAULT_LEAD_SECONDS := 0.3
const R_DIST := 120.0      # 接触半径：球心到触球队员中心的距离（像素）
const V_MIN := 2.0         # 球-人接近速度下限（像素/帧）
const SPAN := 6            # 用最近 6 帧估计接近速度
const H_MIN_FRAMES := 9    # lead_time_seconds 允许范围 0.15–0.45s
const H_MAX_FRAMES := 27
const STEP_MIN := 4.0
const STEP_MAX := 26.0
const AY := 0.278          # 重力加速度：1000 px/s^2 / 3600 = 0.278 px/帧^2
const KX := 0.5
const NET_LIMIT := 21.0
const BAND_CX := 0.5
const BAND_CY := -211.0
const BAND_HX := 32.5
const BAND_HY := 150.0

# ---- 说话人归属阈值（由真实 0.73.1 对局采样标定）----
const TH_S := 0.70         # P(自家副攻二触快球) 超过此值 -> 副攻喊“我来”
const TH_A_PASS := 0.75    # 预判为传球时，P(指定二传/主攻接球) 需超过此值才由他喊“进攻”
const TH_A_SPIKE := 0.80   # 预判为扣球时，P(指定二传/主攻接球) 需超过此值才由他喊“我来”

# ---- 归属模型（41 维特征 + 标准化 + 逻辑回归；离线用 8 局真实 0.73.1 对局拟合）----
const FEATURE_NAMES: Array[String] = ["a_floor", "a_inatk", "a_insp", "a_web", "a_px_d", "a_py", "a_vx_d", "a_vy", "s_floor", "s_inatk", "s_insp", "s_web", "s_px_d", "s_py", "s_vx_d", "s_vy", "o_floor", "o_px_d", "o_py", "bx_d", "by", "bvx_d", "bvy", "tx_d", "ball_speed", "d_a", "d_s", "tx_a", "tx_s", "ball_ttg", "a_landt", "s_landt", "a_gap", "s_a_px", "a_apct", "s_apct", "a_react", "a_web_t", "s_web_t"]
const W_A: Array[float] = [1.41272, 0, 0, 0.274547, -0.229638, 0.229638, -0.176712, -0.257545, -0.110087, 0.415592, 0.0142847, -0.011162, -0.0280422, 0.0280422, -0.15246, 0.0439761, 0.292517, 0.0743034, -0.271561, -0.00174744, -0.0507082, -0.143029, -0.616867, -0.375567, -0.508391, -0.0467674, -0.18015, 0.639995, -0.298531, 0.0439086, 0.129435, 0.623479, -0.145432, 0.00906643, 0.0831941, -0.0464109, -0.120724, -0.0293392, 0.434006, 0.607548]
const MU_A: Array[float] = [0, 0, 0.04, 278.143, -278.143, -135.14, -181.444, -430.482, 0.633846, 0.0215385, 0.0461538, 428.894, -428.894, -84.6349, 453.46, -72.3691, 0.981538, -598.295, -24.7963, -291.875, -422.981, 1.81559, 3.60289, -201.122, 402.254, 320.584, 407.488, 96.2408, 245.605, 4.24177, 42.1263, 12.8218, -50.5046, 3.26385, 0.999692, 0.999077, 0.936923, 27.1186, 177.87]
const SD_A: Array[float] = [1e-09, 1e-09, 0.195959, 226.588, 226.588, 99.7773, 581.25, 446.986, 0.481752, 0.145171, 0.209818, 235.09, 235.09, 122.556, 535.901, 344.286, 0.134613, 268.444, 32.4606, 214.589, 142.234, 3.21659, 6.57444, 287.493, 299.403, 85.0455, 134.356, 112.905, 152.291, 24.7482, 46.0656, 27.2811, 116.147, 205.655, 0.00553846, 0.0199787, 0.243101, 103.764, 148.918]
const W_S: Array[float] = [-2.09502, 0, 0, -0.256373, 0.117528, -0.117528, 0.107338, 0.0463276, 0.370593, -0.504177, -0.0736086, -0.222486, -0.0382662, 0.0382662, 0.16448, 0.0725861, -0.255547, 0.0184877, 0.308979, -0.0215886, -0.151673, 0.00254935, 0.069095, 0.106875, 0.0142598, -0.0550486, 0.271459, -0.577445, -0.116969, -0.364298, -0.0307051, -0.620961, 0.100787, -0.081346, 0.0827236, 0.0353364, 0.0885081, 0.0452512, 0.118863, -0.156413]
const MU_S: Array[float] = [0, 0, 0.04, 278.143, -278.143, -135.14, -181.444, -430.482, 0.633846, 0.0215385, 0.0461538, 428.894, -428.894, -84.6349, 453.46, -72.3691, 0.981538, -598.295, -24.7963, -291.875, -422.981, 1.81559, 3.60289, -201.122, 402.254, 320.584, 407.488, 96.2408, 245.605, 4.24177, 42.1263, 12.8218, -50.5046, 3.26385, 0.999692, 0.999077, 0.936923, 27.1186, 177.87]
const SD_S: Array[float] = [1e-09, 1e-09, 0.195959, 226.588, 226.588, 99.7773, 581.25, 446.986, 0.481752, 0.145171, 0.209818, 235.09, 235.09, 122.556, 535.901, 344.286, 0.134613, 268.444, 32.4606, 214.589, 142.234, 3.21659, 6.57444, 287.493, 299.403, 85.0455, 134.356, 112.905, 152.291, 24.7482, 46.0656, 27.2811, 116.147, 205.655, 0.00553846, 0.0199787, 0.243101, 103.764, 148.918]

var _enabled := false
var _mod_root := ""
var _lead_seconds := DEFAULT_LEAD_SECONDS
var _lead_frames := 18
var _msg_spike := DEFAULT_MSG_SPIKE
var _msg_pass := DEFAULT_MSG_PASS
var _online_mode := DEFAULT_ONLINE_MODE
var _client_fallback := DEFAULT_CLIENT_FALLBACK
var _host_sync_seen := false   # 本局是否已观察到房主同步来的本队 AI 喊话（锁存；离线/新开一局/重载时清零）
var _headless := false

var _tick := 0
var _ball_id := 0
var _ring: Array = []          # [[tick, dist], ...]
var _ring_key := ""
var _resolved_key := ""
var _bubbles: Dictionary = {}  # speaker instance id -> {"text": String, "t0_ms": int}; driven by our own native-timed fade
var _bqc: Node = null
var _bqc_scan_tick := 0
var _sent_count := 0
var _silent_count := 0
var _last_info: Dictionary = {}
const BUBBLE_IN_MS := 500
const BUBBLE_HOLD_MS := 3000
const BUBBLE_OUT_MS := 1000
const BUBBLE_TOTAL_MS := 4500


func apply(mod_root: String) -> void:
	_mod_root = mod_root
	_enabled = true
	_headless = OS.has_feature("headless") or DisplayServer.get_name() == "headless" or DisplayServer.get_name() == ""
	_load_config(mod_root)
	_reset_runtime(true)
	set_physics_process(true)
	set_process(true)
	process_priority = 200
	process_physics_priority = 200
	print(MOD_TAG, " loaded v", VERSION, " lead=", _lead_seconds, "s (", _lead_frames, " frames) msgs=[", _msg_spike, "/", _msg_pass, "] online=", _online_mode, " client_fallback=", _client_fallback)


func reset() -> void:
	_enabled = false
	_clear_our_bubbles()
	_reset_runtime(false)
	set_physics_process(false)
	set_process(false)


func uninstall(_mod_root: String) -> void:
	reset()


func _exit_tree() -> void:
	_enabled = false
	_clear_our_bubbles()


func _reset_runtime(clear_resolved: bool) -> void:
	_tick = 0
	_ball_id = 0
	_ring.clear()
	_ring_key = ""
	if clear_resolved:
		_resolved_key = ""
	_bubbles.clear()
	_host_sync_seen = false


func _process(delta: float) -> void:
	if not _enabled:
		return
	# 气泡时序按“忽略时间缩放的真实秒”走：与原生 tween.set_ignore_time_scale() 一致；
	# 在 --fixed-fps 60 的离线下每帧 1/60s，与真实 60fps 等价。
	var raw_dt := 0.0
	if Engine.time_scale > 0.0001:
		raw_dt = delta / Engine.time_scale
	else:
		raw_dt = 1.0 / 60.0
	_update_bubbles(raw_dt)


func _find_bqc() -> void:
	_bqc = null
	var tree := get_tree()
	if tree == null:
		return
	for n in tree.root.find_children("*", "", true, false):
		if n.get_script() != null and str(n.get_script().resource_path).ends_with("/BetterQuickChat/QuickChat.gd"):
			_bqc = n
			break


func _is_bqc_danmaku() -> bool:
	if _bqc == null or not is_instance_valid(_bqc):
		return false
	return str(_bqc.get("_mode")) == "danmaku"


func _clear_our_bubbles() -> void:
	# 气泡的透明度由本 mod 驱动；停用/卸载时必须把仍属我们的气泡收掉（只还原透明度，不改文字，不碰别人的消息）
	for id in _bubbles:
		var p = instance_from_id(int(id))
		if p != null and is_instance_valid(p) and p is Player:
			var pm: PlayerMessage = p.player_message
			if pm != null and is_instance_valid(pm) and pm.text == str(_bubbles[id]["text"]):
				pm.modulate.a = 0.0
				# 停用/卸载时若还有本 Mod 置起、尚未被打包带走的同步标记，一并撤掉（只可能是权威端发起的；客户端原生标记不碰）
				if pm.should_sync_message and (not Game.is_online_game_started or ServerProcessor.is_authority_packing()):
					pm.should_sync_message = false
	_bubbles.clear()


func _update_bubbles(raw_dt: float) -> void:
	if _bubbles.is_empty():
		return
	var finished: Array = []
	for id in _bubbles:
		var p = instance_from_id(int(id))
		if p == null or not is_instance_valid(p) or not (p is Player):
			finished.append(id)
			continue
		var pm: PlayerMessage = p.player_message
		if pm == null or not is_instance_valid(pm):
			finished.append(id)
			continue
		var elapsed := float(_bubbles[id]["elapsed"]) + raw_dt
		_bubbles[id]["elapsed"] = elapsed
		var a := 0.0
		if elapsed < 0.5:
			a = elapsed / 0.5
		elif elapsed < 3.5:
			a = 1.0
		elif elapsed < 4.5:
			a = 1.0 - (elapsed - 3.5) / 1.0
		else:
			a = 0.0
		pm.modulate.a = clampf(a, 0.0, 1.0)
		if elapsed >= 4.5:
			finished.append(id)
	for id in finished:
		_bubbles.erase(id)


func _load_config(root: String) -> void:
	_lead_seconds = DEFAULT_LEAD_SECONDS
	_msg_spike = DEFAULT_MSG_SPIKE
	_msg_pass = DEFAULT_MSG_PASS
	_online_mode = DEFAULT_ONLINE_MODE
	_client_fallback = DEFAULT_CLIENT_FALLBACK
	if root == "":
		return
	var path := root.path_join("config.json")
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if not (data is Dictionary):
		return
	var raw_lead = data.get("lead_time_seconds", DEFAULT_LEAD_SECONDS)
	if raw_lead is float or raw_lead is int:
		_lead_seconds = clampf(float(raw_lead), 0.15, 0.45)
	var ms := str(data.get("message_spike", DEFAULT_MSG_SPIKE)).strip_edges()
	var mp := str(data.get("message_pass", DEFAULT_MSG_PASS)).strip_edges()
	if ms != "":
		_msg_spike = PlayerMessage.clip(ms, MAX_MESSAGE_LENGTH)
	if mp != "":
		_msg_pass = PlayerMessage.clip(mp, MAX_MESSAGE_LENGTH)
	var om := str(data.get("online_mode", DEFAULT_ONLINE_MODE)).strip_edges().to_lower()
	if om == "own" or om == "all" or om == "off":
		_online_mode = om
	var raw_fb = data.get("online_client_fallback", DEFAULT_CLIENT_FALLBACK)
	if raw_fb is bool:
		_client_fallback = raw_fb
	elif raw_fb is String:
		_client_fallback = not (str(raw_fb).strip_edges().to_lower() in ["false", "0", "off", "no"])
	_lead_frames = clampi(int(round(_lead_seconds * 60.0)), H_MIN_FRAMES, H_MAX_FRAMES)


func _is_online_authority() -> bool:
	# 联机权威端（房主/主机/本地权威）才生成喊话；与 ServerProcessor 打包判定同一条件。
	return _online_mode != "off" and Game.is_online_game_started and Game.is_in_room and ServerProcessor.is_authority_packing()


func _own_team_id() -> int:
	# 房主“真正占着”的队伍：cur_player 必须有效、是联机场上单位，并且房间表里该槽位的 player_id == 本机 peer_id。
	# 光看 Game.cur_player 不够：教学/演示等原版流程也可能临时给它赋值（例如开局前的后台发球教程）。
	var cp: Player = Game.cur_player
	if cp == null or not is_instance_valid(cp) or cp.team == null:
		return 0
	if cp.state != Player.State.Player or not cp.is_local:
		return 0
	if cp.slot_index < 1:
		return 0
	var gi: int = cp.team.id * 1000 + cp.slot_index
	var hero: Dictionary = Game.room_heroes.get(gi, {})
	if int(hero.get("player_id", -1)) != Game.peer_id:
		return 0
	return cp.team.id


func _is_online_client_fallback() -> bool:
	# 非房主客户端本地回退：房主没发同步（或没装）时，客户端用同步来的状态给自己队伍的远端 AI 做同一套预测，只在本机显示。
	return _online_mode != "off" and _client_fallback and Game.is_online_game_started and Game.is_in_room and not ServerProcessor.is_authority_packing()


func _online_active() -> bool:
	if _online_mode == "off" or not Game.is_in_room:
		return false
	if ServerProcessor.is_authority_packing():
		# 权威端：own（默认）只给房主自己所在队伍的 AI 喊话，观战/未上场保持沉默；all 两队都喊
		if _online_mode == "all":
			return true
		return _own_team_id() != 0
	# 非房主客户端：本地回退只报自己队伍；收到房主同步来的本队 AI 喊话后锁存暂停（本局不再生成）
	if not _client_fallback:
		return false
	if _host_sync_seen:
		return false
	return _own_team_id() != 0


func _team_allowed(team: Team) -> bool:
	if not Game.is_online_game_started:
		return true
	if ServerProcessor.is_authority_packing() and _online_mode == "all":
		return true
	# 权威端 own 与非房主客户端回退：都只报自己真正占着槽位的队伍
	return _own_team_id() == team.id


func _check_host_sync_latch() -> void:
	# 只在“非房主客户端、回退可能生效”时调用。观察本队远端 AI 的原生气泡：房主同步来的 msg 经原版
	# ServerProcessor._apply_player_sync() 写 message 后，原版 message_change() 会把该球员的 should_sync_message 置 true；
	# 本 Mod 自己写回退气泡时一律保持 false。因此本队任一远端 AI 的 should_sync_message==true ⇒ 房主同步已到。
	# 处理：锁存暂停本地回退；若正在驱动的本地气泡被同步接管，立即放手（移出 _bubbles），交给原版 tween 显示。
	var own := _own_team_id()
	if own == 0:
		return
	for q in Game.players:
		if q == null or not is_instance_valid(q) or q.team == null or q.team.id != own:
			continue
		if q.is_local or q.state != Player.State.AI:
			continue
		var qm: PlayerMessage = q.player_message
		if qm == null or not is_instance_valid(qm):
			continue
		if qm.should_sync_message:
			_host_sync_seen = true
			var qid := q.get_instance_id()
			if _bubbles.has(qid):
				_bubbles.erase(qid)


func _is_active() -> bool:
	if not _enabled:
		return false
	if not Game.is_game_started:
		return false
	if Game.is_stop:
		return false
	if Game.is_starting_set:
		return false
	if Game.in_replay_session or ServerProcessor.is_replay:
		return false
	if Game.is_in_setting:
		return false
	if Game.is_typing():
		return false
	if GameCanvs.state != GameCanvs.State.FIGHT:
		return false
	if Engine.time_scale <= 0.0:
		return false
	if not _headless and not DisplayServer.window_is_focused():
		return false
	if Game.is_online_game_started:
		return _online_active()
	return true


func _physics_process(_delta: float) -> void:
	if not _enabled:
		return
	_tick += 1
	_bqc_scan_tick += 1
	if _bqc_scan_tick >= 120 or _bqc == null or not is_instance_valid(_bqc):
		_bqc_scan_tick = 0
		_find_bqc()
	# 联机锁存：离开联机对局（结束/退出/重开前）清零；非房主客户端每帧观察房主同步是否已到
	if not Game.is_online_game_started:
		_host_sync_seen = false
	elif not ServerProcessor.is_authority_packing():
		_check_host_sync_latch()
	if not _is_active():
		_ring.clear()
		_ring_key = ""
		return
	var ball: Ball = RoundManager.ball
	if ball == null or not is_instance_valid(ball):
		_ring.clear()
		_ring_key = ""
		return
	var bid := ball.get_instance_id()
	if bid != _ball_id:
		_ball_id = bid
		_ring.clear()
		_ring_key = ""
		_resolved_key = ""
	if ball.hit_times != 1 or ball.is_service or ball.is_falled:
		_ring.clear()
		_ring_key = ""
		return
	var team: Team = ball.belonging
	if team == null or not is_instance_valid(team) or (team.id != 1 and team.id != 2):
		_ring.clear()
		_ring_key = ""
		return
	if not _team_allowed(team):
		# 联机 own 模式：只报房主自己队伍的二触；对面队伍（以及 cur_player 丢失/换边中途）一律不生成
		_ring.clear()
		_ring_key = ""
		return
	var p: Player = team.pass_ball_player
	if p == null or not is_instance_valid(p):
		_ring.clear()
		_ring_key = ""
		return
	# 离线 / 联机权威端：只预测本机模拟的球员（is_local）；非房主客户端回退：本队 AI 是权威端模拟后同步来的远端单位
	# （is_local=false），只对这类远端 AI 预测。其余条件与离线一致。
	var fb_client := _is_online_client_fallback()
	if p.team != team or p.disabled or p.is_hit:
		_ring.clear()
		_ring_key = ""
		return
	if fb_client:
		if p.is_local:
			_ring.clear()
			_ring_key = ""
			return
	elif not p.is_local:
		_ring.clear()
		_ring_key = ""
		return
	if p.state != Player.State.AI or p.action_node == null:
		_ring.clear()
		_ring_key = ""
		return
	if not fb_client and not p.action_node.ai_enabled:
		# ai_enabled 是本机人机运行开关：离线/权威端照旧检查；非房主客户端对远端 AI 不依赖它（默认 true，但不应作为排除条件）
		_ring.clear()
		_ring_key = ""
		return
	var pname := p.player_name
	if pname != "MainAtker" and pname != "SecondAtker":
		_ring.clear()
		_ring_key = ""
		return
	var key := "%d|%d|%d" % [team.id, p.get_instance_id(), ball.big_hit_times]
	if key != _ring_key:
		_ring.clear()
		_ring_key = key
	if _resolved_key == key:
		return
	if not _ring.is_empty() and int(_ring[_ring.size() - 1][0]) != _tick - 1:
		_ring.clear()
	var d := ball.global_position.distance_to(p.global_position)
	_ring.append([_tick, d])
	while _ring.size() > SPAN + 1:
		_ring.pop_front()
	if _ring.size() < SPAN + 1:
		return
	var v: float = (float(_ring[0][1]) - float(_ring[_ring.size() - 1][1])) / float(SPAN)
	if v <= V_MIN:
		return
	var tc: float = (d - R_DIST) / v
	if tc > float(_lead_frames) or tc < 0.0:
		return
	if p.is_on_floor() or p.is_in_atk_area:
		return
	_resolved_key = key
	_resolve_callout(ball, team, p, tc, d, v)


func _find_teammate(team: Team, wanted_name: String) -> Player:
	for q in team.players:
		if q != null and is_instance_valid(q) and q.player_name == wanted_name:
			return q
	return null


func _resolve_callout(ball: Ball, team: Team, p: Player, tc: float, d: float, v: float) -> void:
	var sub := _find_teammate(team, "SubAtker")
	var other: Player = null
	for q in team.players:
		if q != null and q != p and q != sub:
			other = q
			break
	var steps := clampf(tc, STEP_MIN, STEP_MAX)
	var fc := _forecast(ball, team, p, steps)
	var info := {
		"tick": _tick, "frame": int(Engine.get_physics_frames()), "team": team.id, "big": ball.big_hit_times,
		"passactor": p.player_name, "passactor_idx": p.index, "passactor_slot": (team.id - 1) * 3 + (p.index - 1),
		"tc": tc, "d": d, "v": v, "steps": steps,
		"pred_spike": fc["pred_spike"], "web_ok": fc["web_ok"], "band_ok": fc["band_ok"], "high_ok": fc["high_ok"], "can2": fc["can2"],
		"min_clr": fc["min_clr"], "who": fc["who"], "bx": fc["bx"], "by": fc["by"], "bx_f": fc["bx_f"], "by_f": fc["by_f"], "px": fc["px"], "py": fc["py"], "px_f": fc["px_f"],
		"pA": -1.0, "pS": -1.0, "speaker": "", "speaker_team": 0, "speaker_idx": 0, "speaker_slot": -1, "text": "", "why": "silent",
	}
	if sub != null and is_instance_valid(sub) and other != null and is_instance_valid(other):
		var feats := _features(ball, team, p, sub, other)
		var pA := _logistic(feats, W_A, MU_A, SD_A)
		var pS := _logistic(feats, W_S, MU_S, SD_S)
		info["pA"] = pA
		info["pS"] = pS
		if OS.get_environment("TC_DEBUG_FEATS") == "1":
			info["feats"] = feats.duplicate()
		var speaker: Player = null
		var text := ""
		var why := "silent"
		if pS > TH_S:
			speaker = sub
			text = _msg_spike
			why = "sub_quick"
		else:
			var th := TH_A_SPIKE if bool(fc["pred_spike"]) else TH_A_PASS
			if pA > th:
				speaker = p
				text = _msg_spike if bool(fc["pred_spike"]) else _msg_pass
				why = "forecast"
		if speaker != null and text != "":
			info["speaker"] = speaker.player_name
			info["speaker_team"] = speaker.team.id if speaker.team != null else 0
			info["speaker_idx"] = speaker.index
			info["speaker_slot"] = (speaker.team.id - 1) * 3 + (speaker.index - 1) if speaker.team != null else -1
			info["text"] = text
			info["why"] = why
			_say(speaker, text)
			_sent_count += 1
		else:
			_silent_count += 1
	else:
		_silent_count += 1
	_last_info = info
	callout_emitted.emit(info)


func _say(speaker: Player, text: String) -> void:
	var pm: PlayerMessage = speaker.player_message
	if pm == null:
		return
	var clipped := PlayerMessage.clip(text, MAX_MESSAGE_LENGTH)
	# 只写原生气泡的文字/颜色/透明度：与原版快捷按钮相同的颜色与 0.5s 淡入-3s 保持-1s 淡出时序。
	# 透明度由本 mod 每帧驱动，避免原版 message_change() 的异步 tween 在 4.5s 内重复喊话时互相覆盖。
	# 离线：只在本机显示（原版 ServerProcessor 看 should_sync_message 决定是否放进联机同步包，离线保持 false）。
	# 联机权威端：置 true，交给原版 ServerProcessor.build_player_reliable_data() 在下一拍把 msg（文字+颜色）打进
	#   权威可靠包并自动清回 false；客户端由原版 _apply_player_sync() 写远端 AI 的原生气泡。本 Mod 不发任何自定义包。
	var sync_out := _is_online_authority()
	pm.color = COLOR_SPIKE if text == _msg_spike else COLOR_PASS
	pm.modulate.a = 0.0
	pm.text = clipped
	pm.should_sync_message = sync_out
	_bubbles[speaker.get_instance_id()] = {"text": clipped, "elapsed": 0.0}
	# 与 BetterQuickChat 弹幕模式共存：BQC 监听 on_message_change，仅在它处于弹幕模式时补发（气泡模式下不触发原版淡入协程）
	if _bqc != null and is_instance_valid(_bqc) and str(_bqc.get("_mode")) == "danmaku":
		if not pm.on_message_change.is_connected(_on_bubble_changed):
			pm.on_message_change.connect(_on_bubble_changed)
		pm.on_message_change.emit()
		# 原版 message_change()（同样挂在该信号上）会把 should_sync_message 置 true：
		# 联机权威端保留 true 交给原版打包；离线/非权威端清回 false，保证不留同步标记。
		pm.should_sync_message = sync_out


func _on_bubble_changed() -> void:
	# 占位回调；BQC 的 _on_danmaku_message 已在同一信号上，负责生成弹幕
	pass


func _clamp_side(x: float, team_id: int) -> float:
	if team_id == 1:
		return minf(-NET_LIMIT, x)
	return maxf(NET_LIMIT, x)


func _forecast(ball: Ball, team: Team, p: Player, steps: float) -> Dictionary:
	var team_id := team.id
	var bx := ball.global_position.x
	var by := ball.global_position.y
	var bvx := ball.velocity.x / 60.0
	var bvy := ball.velocity.y / 60.0
	var bx_f := bx + bvx * steps
	var by_f := by + bvy * steps + 0.5 * AY * steps * steps
	var px := p.global_position.x
	var py := p.global_position.y
	var pvx := p.velocity.x / 60.0
	var on_floor := p.is_on_floor()
	var px_f := _clamp_side(px + pvx * steps * (0.5 if on_floor else 1.0), team_id)
	var pname := p.player_name
	var clr_margin := 16.0 if pname == "MainAtker" else 24.0
	var high_thr := 190.0 if pname == "MainAtker" else 200.0
	# 预测触球时刻“网带区域”是否有人（不含触球者本人；其起跳扣球动画一旦开始便不可被打断）
	var min_clr := 99.0
	var who := ""
	var pid := p.get_instance_id()
	for q in Game.players:
		if q == null or not is_instance_valid(q):
			continue
		if q.get_instance_id() == pid or q.team == null:
			continue
		var qx := q.global_position.x
		var qy := q.global_position.y
		var qx_f: float
		var qy_f: float
		if q.is_on_floor():
			qx_f = qx
			qy_f = qy
		else:
			var qvx := q.velocity.x / 60.0
			var qvy := q.velocity.y / 60.0
			qy_f = qy + qvy * steps + 0.5 * AY * steps * steps
			qx_f = _clamp_side(qx + qvx * steps * KX, q.team.id)
		var r := 20.0 * (1.1 if q.player_name == "MainAtker" else 1.0)
		var dx := maxf(absf(qx_f - BAND_CX) - BAND_HX, 0.0)
		var dy := maxf(absf(qy_f - BAND_CY) - BAND_HY, 0.0)
		var clr := sqrt(dx * dx + dy * dy) - r
		if clr < min_clr:
			min_clr = clr
			who = q.player_name
	var web_ok := absf(bx) < 200.0 or absf(px_f) < 200.0
	var band_ok := min_clr > clr_margin
	var high_ok := (-by_f) >= high_thr
	var can2 := p.action_node != null and p.action_node.can_second_atk
	var ball_in := absf(bx_f) < 900.0
	var pred_spike := bool(can2 and band_ok and high_ok and web_ok and ball_in)
	return {
		"pred_spike": pred_spike, "can2": can2, "web_ok": web_ok, "band_ok": band_ok, "high_ok": high_ok, "min_clr": min_clr, "who": who,
		"bx": bx, "by": by, "bx_f": bx_f, "by_f": by_f, "px": px, "py": py, "px_f": px_f,
	}


func _land_time(py: float, vy_per_frame: float) -> float:
	var disc := vy_per_frame * vy_per_frame + 2.0 * AY * (py + 22.0)
	if disc < 0.0:
		return -1.0
	return (-vy_per_frame + sqrt(disc)) / AY


func _features(ball: Ball, team: Team, p: Player, sub: Player, other: Player) -> Array[float]:
	var dirn := 1.0 if team.id == 1 else -1.0
	var bx := ball.global_position.x
	var by := ball.global_position.y
	var bvx_f := ball.velocity.x / 60.0
	var bvy_f := ball.velocity.y / 60.0
	var tx := ball.target_position.global_position.x
	var a_px := p.global_position.x
	var a_py := p.global_position.y
	var s_px := sub.global_position.x
	var s_py := sub.global_position.y
	var o_px := other.global_position.x
	var o_py := other.global_position.y
	var a_vx := p.velocity.x
	var a_vy := p.velocity.y
	var s_vx := sub.velocity.x
	var s_vy := sub.velocity.y
	var f: Array[float] = []
	# 顺序必须与 FEATURE_NAMES / 训练一致
	f.append(1.0 if p.is_on_floor() else 0.0)                      # a_floor
	f.append(1.0 if p.is_in_atk_area else 0.0)                     # a_inatk
	f.append(1.0 if p.is_in_spike_area else 0.0)                   # a_insp
	f.append(p.web_dis)                                            # a_web
	f.append(a_px * dirn)                                          # a_px_d
	f.append(a_py)                                                 # a_py
	f.append(a_vx * dirn)                                          # a_vx_d
	f.append(a_vy)                                                 # a_vy
	f.append(1.0 if sub.is_on_floor() else 0.0)                    # s_floor
	f.append(1.0 if sub.is_in_atk_area else 0.0)                   # s_inatk
	f.append(1.0 if sub.is_in_spike_area else 0.0)                 # s_insp
	f.append(sub.web_dis)                                          # s_web
	f.append(s_px * dirn)                                          # s_px_d
	f.append(s_py)                                                 # s_py
	f.append(s_vx * dirn)                                          # s_vx_d
	f.append(s_vy)                                                 # s_vy
	f.append(1.0 if other.is_on_floor() else 0.0)                  # o_floor
	f.append(o_px * dirn)                                          # o_px_d
	f.append(o_py)                                                 # o_py
	f.append(bx * dirn)                                            # bx_d
	f.append(by)                                                   # by
	f.append(bvx_f * dirn)                                         # bvx_d
	f.append(bvy_f)                                                # bvy
	f.append(tx * dirn)                                            # tx_d
	f.append(ball.velocity.length())                               # ball_speed
	f.append(Vector2(a_px - bx, a_py - by).length())               # d_a
	f.append(Vector2(s_px - bx, s_py - by).length())               # d_s
	f.append(absf(a_px - tx))                                      # tx_a
	f.append(absf(s_px - tx))                                      # tx_s
	f.append(_land_time(by, bvy_f))                                # ball_ttg
	f.append(_land_time(a_py, a_vy / 60.0))                        # a_landt
	f.append(_land_time(s_py, s_vy / 60.0))                        # s_landt
	f.append(a_py - s_py)                                          # a_gap
	f.append(s_px - a_px)                                          # s_a_px
	f.append(p.atk_area.percent)                                   # a_apct
	f.append(sub.atk_area.percent)                                 # s_apct
	f.append(1.0 if p.is_reaction_over else 0.0)                   # a_react
	f.append(absf(a_px) - absf(tx))                                # a_web_t
	f.append(absf(s_px) - absf(tx))                                # s_web_t
	return f


func _logistic(x: Array[float], w: Array[float], mu: Array[float], sd: Array[float]) -> float:
	var z := 0.0
	var n := mini(x.size(), mu.size())
	for i in n:
		var s := sd[i]
		if s <= 0.0:
			s = 1e-09
		z += w[i + 1] * ((x[i] - mu[i]) / s)
	z += w[0]
	if z >= 0.0:
		return 1.0 / (1.0 + exp(-z))
	var ez := exp(z)
	return ez / (1.0 + ez)
