extends Node3D
## 瀬戸内グランプリ (Low Poly Racer) - a small low-poly 3D arcade racing game.
## Everything (track, cars, sea, islands, HUD, sounds) is generated in code.
## Race 5 rival cars over 3 laps. Phone touch buttons + PC keyboard.
## Japanese UI font: subset of Noto Sans CJK JP Bold (OFL), embedded as
## base64 text in jp_font.gd so the published source stays text-only.

const JpFont := preload("res://jp_font.gd")

const NAVY := Color(0.05, 0.16, 0.34)
const NAVY_PANEL := Color(0.04, 0.14, 0.30, 0.82)
const YELLOW := Color(1.0, 0.78, 0.08)
const SKY_BLUE := Color(0.55, 0.82, 0.97)

enum State { TITLE, COUNTDOWN, RACING, PAUSED, FINISHED }

const TOTAL_LAPS := 3
const ROAD_HALF := 7.0
const TRACK_SAMPLES := 512
const MAX_SPEED := 46.0
const NITRO_MAX_SPEED := 61.0
const REVERSE_MAX := -12.0
const RIVAL_COUNT := 5

const RIVAL_DEFS := [
	{"name": "RUBY", "color": "#e63b2e", "speed": 40.5},
	{"name": "AZURE", "color": "#2e7fe6", "speed": 39.6},
	{"name": "MINT", "color": "#2ec46a", "speed": 38.8},
	{"name": "GRAPE", "color": "#8b4de6", "speed": 38.0},
	{"name": "HONEY", "color": "#f2a81d", "speed": 37.2},
]

var state: State = State.TITLE
var rng := RandomNumberGenerator.new()

# Track data
var track_points: Array = []       # Vector3 centerline samples
var track_tangents: Array = []     # Vector3
var track_normals: Array = []      # Vector3 (right side)
var track_cum: Array = []          # cumulative arc length at each sample
var track_length := 0.0

# Player
var player: Dictionary = {}
var player_pos := Vector3.ZERO
var player_yaw := 0.0
var player_speed := 0.0
var player_steer := 0.0
var player_progress := 0.0         # metres along the track, can be negative on the grid
var player_prev_s := 0.0
var player_nearest_idx := 0
var player_lateral := 0.0
var player_lap := 1
var nitro := 50.0
var nitro_active := false
var auto_accel := false
var bump_cooldown := 0.0

var rivals: Array = []

# Race timing
var race_time := 0.0
var lap_time := 0.0
var best_lap := 0.0
var last_lap := 0.0
var countdown := 0.0
var countdown_last_int := 4
var banner_timer := 0.0
var finish_position := 0
var player_finished := false
var session_best_lap := 0.0
var sound_on := true
var jp_font: FontFile

# Input
var touch_flags := {"left": false, "right": false, "gas": false, "brake": false, "nitro": false}
var test_override := {}

# Scene nodes
var camera: Camera3D
var cam_pos := Vector3.ZERO
var title_angle := 0.0
var clouds: Array = []
var elapsed := 0.0

# HUD
var hud_layer: CanvasLayer
var pos_label: Label
var lap_label: Label
var time_label: Label
var best_label: Label
var title_best_label: Label
var sound_btn: Button
var speed_label: Label
var banner_label: Label
var countdown_label: Label
var wrong_way_label: Label
var auto_label: Label
var nitro_bar: ProgressBar
var minimap: Minimap
var title_panel: PanelContainer
var pause_panel: PanelContainer
var finish_panel: PanelContainer
var finish_title: Label
var finish_detail: Label
var touch_controls: Array = []
var race_hud: Array = []

# Audio
var sounds := {}
var audio_players: Array = []
var audio_index := 0
var engine_player: AudioStreamPlayer


class Minimap:
	extends Control
	var points: PackedVector2Array = PackedVector2Array()
	var dots: Array = []  # {pos: Vector2 (0..1), color: Color, big: bool}
	var bg: StyleBoxFlat

	func _init() -> void:
		bg = StyleBoxFlat.new()
		bg.bg_color = Color(0.05, 0.1, 0.16, 0.55)
		bg.set_corner_radius_all(10)

	func _draw() -> void:
		draw_style_box(bg, Rect2(Vector2.ZERO, size))
		if points.size() > 1:
			var scaled := PackedVector2Array()
			for p in points:
				scaled.append(Vector2(p.x * size.x, p.y * size.y))
			draw_polyline(scaled, Color(1, 1, 1, 0.85), 3.0, true)
		for d in dots:
			var p: Vector2 = d["pos"]
			var c: Color = d["color"]
			var r := 5.0 if d["big"] else 3.5
			draw_circle(Vector2(p.x * size.x, p.y * size.y), r + 1.5, Color(0, 0, 0, 0.6))
			draw_circle(Vector2(p.x * size.x, p.y * size.y), r, c)


func _ready() -> void:
	rng.seed = 20261223
	_load_jp_font()
	_load_best_lap()
	_build_track_data()
	_build_environment()
	_build_track_meshes()
	_build_decorations()
	_build_cars()
	_build_hud()
	_build_audio()
	_reset_grid()
	_show_title()
	var args := OS.get_cmdline_user_args()
	if "--selftest" in args:
		_run_selftest.call_deferred()
	elif "--screenshot" in args:
		_take_screenshot.call_deferred(args)


func _load_jp_font() -> void:
	var raw := Marshalls.base64_to_raw(JpFont.base64())
	jp_font = FontFile.new()
	jp_font.data = raw
	jp_font.antialiasing = TextServer.FONT_ANTIALIASING_GRAY


func _load_best_lap() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("user://setouchi_gp.cfg") == OK:
		var saved := float(cfg.get_value("records", "best_lap", 0.0))
		session_best_lap = saved if saved > 10.0 else 0.0


func _save_best_lap() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("records", "best_lap", session_best_lap)
	cfg.save("user://setouchi_gp.cfg")


func _note_best_lap(value: float) -> void:
	# Ignore implausible values (e.g. teleports in the self-test).
	if value > 10.0 and (session_best_lap == 0.0 or value < session_best_lap):
		session_best_lap = value
		_save_best_lap()


func _set_sound(on: bool) -> void:
	sound_on = on
	AudioServer.set_bus_mute(0, not on)
	if sound_btn != null:
		sound_btn.text = "音: オン" if on else "音: オフ"


# ------------------------------------------------------------------ track data

func _build_track_data() -> void:
	var control := [
		Vector2(0, -120), Vector2(55, -115), Vector2(95, -85), Vector2(105, -40),
		Vector2(80, -5), Vector2(95, 35), Vector2(75, 75), Vector2(35, 95),
		Vector2(-5, 80), Vector2(-35, 100), Vector2(-80, 85), Vector2(-100, 45),
		Vector2(-80, 5), Vector2(-105, -35), Vector2(-85, -80), Vector2(-45, -105),
	]
	var n := control.size()
	var per_segment := TRACK_SAMPLES / n
	for i in n:
		var p0: Vector2 = control[(i - 1 + n) % n]
		var p1: Vector2 = control[i]
		var p2: Vector2 = control[(i + 1) % n]
		var p3: Vector2 = control[(i + 2) % n]
		for j in per_segment:
			var t := float(j) / float(per_segment)
			var t2 := t * t
			var t3 := t2 * t
			var p := 0.5 * ((2.0 * p1) + (-p0 + p2) * t
				+ (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
				+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)
			track_points.append(Vector3(p.x, 0.0, p.y))
	for i in TRACK_SAMPLES:
		var prev: Vector3 = track_points[(i - 1 + TRACK_SAMPLES) % TRACK_SAMPLES]
		var next: Vector3 = track_points[(i + 1) % TRACK_SAMPLES]
		var tangent := (next - prev)
		tangent.y = 0.0
		tangent = tangent.normalized()
		track_tangents.append(tangent)
		track_normals.append(Vector3(-tangent.z, 0.0, tangent.x))
	track_cum.append(0.0)
	for i in range(1, TRACK_SAMPLES):
		var d: float = (track_points[i] as Vector3).distance_to(track_points[i - 1])
		track_cum.append(track_cum[i - 1] + d)
	track_length = track_cum[TRACK_SAMPLES - 1] + (track_points[0] as Vector3).distance_to(track_points[TRACK_SAMPLES - 1])


func _wrap_distance(d: float) -> float:
	var r := fmod(d, track_length)
	if r < 0.0:
		r += track_length
	return r


## Returns {pos, tangent, normal} at arc distance d along the centerline.
func _point_at(d: float) -> Dictionary:
	var target := _wrap_distance(d)
	var lo := 0
	var hi := TRACK_SAMPLES - 1
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		if track_cum[mid] <= target:
			lo = mid
		else:
			hi = mid - 1
	var i := lo
	var j := (i + 1) % TRACK_SAMPLES
	var seg_start: float = track_cum[i]
	var seg_end: float = track_length if j == 0 else track_cum[j]
	var seg_len := maxf(seg_end - seg_start, 0.0001)
	var f := clampf((target - seg_start) / seg_len, 0.0, 1.0)
	var pos: Vector3 = (track_points[i] as Vector3).lerp(track_points[j], f)
	var tangent: Vector3 = (track_tangents[i] as Vector3).lerp(track_tangents[j], f).normalized()
	var normal := Vector3(-tangent.z, 0.0, tangent.x)
	return {"pos": pos, "tangent": tangent, "normal": normal}


func _yaw_of(tangent: Vector3) -> float:
	return atan2(-tangent.x, -tangent.z)


func _forward_of(yaw: float) -> Vector3:
	return Vector3(-sin(yaw), 0.0, -cos(yaw))


# --------------------------------------------------------------- scene building

var _material_cache := {}


func _mat(color: Color, unshaded := false) -> StandardMaterial3D:
	var key := str(color) + ("u" if unshaded else "s")
	if _material_cache.has(key):
		return _material_cache[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.95
	m.metallic = 0.0
	if unshaded:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_material_cache[key] = m
	return m


func _add_box(parent: Node3D, pos: Vector3, size: Vector3, color: Color, rot_y := 0.0, unshaded := false) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = _mat(color, unshaded)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.position = pos
	inst.rotation.y = rot_y
	parent.add_child(inst)
	return inst


func _add_cone(parent: Node3D, pos: Vector3, radius: float, height: float, color: Color, segments := 7) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.0
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = segments
	mesh.material = _mat(color)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.position = pos
	parent.add_child(inst)
	return inst


func _add_cylinder(parent: Node3D, pos: Vector3, radius: float, height: float, color: Color, segments := 10) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = segments
	mesh.material = _mat(color)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.position = pos
	parent.add_child(inst)
	return inst


func _build_environment() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color.html("#8fd0f2")
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color.html("#cfe6ff")
	e.ambient_light_energy = 0.75
	e.fog_enabled = true
	e.fog_light_color = Color.html("#a8d2f0")
	e.fog_density = 0.0
	e.fog_depth_begin = 190.0
	e.fog_depth_end = 460.0
	e.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.environment = e
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52.0, -35.0, 0.0)
	sun.light_energy = 1.15
	sun.light_color = Color.html("#fff2d8")
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 340.0
	add_child(sun)

	camera = Camera3D.new()
	camera.fov = 68.0
	camera.far = 900.0
	add_child(camera)
	cam_pos = Vector3(0, 26, -160)
	camera.position = cam_pos
	camera.look_at(Vector3(0, 0, -110), Vector3.UP)

	# Sea all around, with a sandy-rimmed green island holding the circuit.
	var sea_mesh := PlaneMesh.new()
	sea_mesh.size = Vector2(1800, 1800)
	sea_mesh.material = _mat(Color.html("#1d8fd1"))
	var sea := MeshInstance3D.new()
	sea.mesh = sea_mesh
	sea.position.y = -0.55
	add_child(sea)
	_add_cylinder(self, Vector3(0, -0.42, 0), 205.0, 0.45, Color.html("#eed9a4"), 40)
	_add_cylinder(self, Vector3(0, -0.24, 0), 196.0, 0.4, Color.html("#4da653"), 40)


func _ribbon_mesh(inner: float, outer: float, y: float, color_a: Color, color_b: Color, alternate_every := 0) -> MeshInstance3D:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var step := 2
	var count := TRACK_SAMPLES / step
	for k in count:
		var i := k * step
		var j := (i + step) % TRACK_SAMPLES
		var p_i: Vector3 = track_points[i]
		var p_j: Vector3 = track_points[j]
		var n_i: Vector3 = track_normals[i]
		var n_j: Vector3 = track_normals[j]
		var a := p_i + n_i * inner + Vector3(0, y, 0)
		var b := p_i + n_i * outer + Vector3(0, y, 0)
		var c := p_j + n_j * outer + Vector3(0, y, 0)
		var d := p_j + n_j * inner + Vector3(0, y, 0)
		var col := color_a
		if alternate_every > 0 and (k / alternate_every) % 2 == 1:
			col = color_b
		for v in [a, b, c, a, c, d]:
			verts.append(v)
			normals.append(Vector3.UP)
			colors.append(col)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 1.0
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, m)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	add_child(inst)
	return inst


func _quad_mesh(quads: Array, y: float) -> MeshInstance3D:
	# quads: [{corners: [Vector3 x4], color: Color}]
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	for q in quads:
		var cs: Array = q["corners"]
		var col: Color = q["color"]
		for idx in [0, 1, 2, 0, 2, 3]:
			var v: Vector3 = cs[idx]
			v.y = y
			verts.append(v)
			normals.append(Vector3.UP)
			colors.append(col)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 1.0
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, m)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	add_child(inst)
	return inst


func _build_track_meshes() -> void:
	# Runoff apron, curbs, road, edge lines
	_ribbon_mesh(-ROAD_HALF - 4.5, ROAD_HALF + 4.5, 0.01, Color.html("#d8c9a3"), Color.html("#d8c9a3"))
	_ribbon_mesh(ROAD_HALF, ROAD_HALF + 1.1, 0.03, Color.html("#e63b2e"), Color.html("#f5f5f5"), 2)
	_ribbon_mesh(-ROAD_HALF - 1.1, -ROAD_HALF, 0.03, Color.html("#f5f5f5"), Color.html("#e63b2e"), 2)
	_ribbon_mesh(-ROAD_HALF, ROAD_HALF, 0.02, Color.html("#434854"), Color.html("#434854"))
	_ribbon_mesh(ROAD_HALF - 0.35, ROAD_HALF - 0.05, 0.035, Color.html("#ffffff"), Color.html("#ffffff"))
	_ribbon_mesh(-ROAD_HALF + 0.05, -ROAD_HALF + 0.35, 0.035, Color.html("#ffffff"), Color.html("#ffffff"))

	# Center dashes
	var dashes := []
	var d := 6.0
	while d < track_length:
		var a := _point_at(d)
		var b := _point_at(d + 3.0)
		var na: Vector3 = a["normal"]
		var nb: Vector3 = b["normal"]
		dashes.append({
			"corners": [a["pos"] - na * 0.18, a["pos"] + na * 0.18, b["pos"] + nb * 0.18, b["pos"] - nb * 0.18],
			"color": Color.html("#ffd84d"),
		})
		d += 9.0
	_quad_mesh(dashes, 0.04)

	# Checkered start line
	var checks := []
	var start := _point_at(0.0)
	var sn: Vector3 = start["normal"]
	var st: Vector3 = start["tangent"]
	var cols := 10
	var rows := 2
	for r in rows:
		for c in cols:
			var lat0 := -ROAD_HALF + (2.0 * ROAD_HALF) * float(c) / float(cols)
			var lat1 := -ROAD_HALF + (2.0 * ROAD_HALF) * float(c + 1) / float(cols)
			var base: Vector3 = start["pos"] + st * (float(r) * 1.4 - 1.4)
			checks.append({
				"corners": [base + sn * lat0, base + sn * lat1,
					base + st * 1.4 + sn * lat1, base + st * 1.4 + sn * lat0],
				"color": Color.html("#1c1e24") if (r + c) % 2 == 0 else Color.html("#ffffff"),
			})
	_quad_mesh(checks, 0.045)

	# Start gantry
	var gantry := Node3D.new()
	gantry.position = start["pos"]
	gantry.rotation.y = _yaw_of(st)
	add_child(gantry)
	_add_box(gantry, Vector3(-ROAD_HALF - 1.6, 3.4, 0), Vector3(0.8, 6.8, 0.8), Color.html("#f5f5f5"))
	_add_box(gantry, Vector3(ROAD_HALF + 1.6, 3.4, 0), Vector3(0.8, 6.8, 0.8), Color.html("#f5f5f5"))
	_add_box(gantry, Vector3(0, 7.1, 0), Vector3(2.0 * ROAD_HALF + 4.0, 1.5, 0.7), NAVY)
	_add_box(gantry, Vector3(0, 7.78, 0), Vector3(2.0 * ROAD_HALF + 4.0, 0.18, 0.74), YELLOW)
	for side in [1.0, -1.0]:
		var sign := Label3D.new()
		sign.text = "瀬戸内グランプリ"
		sign.font = jp_font
		sign.font_size = 128
		sign.pixel_size = 0.0075
		sign.modulate = Color.WHITE
		sign.outline_size = 10
		sign.outline_modulate = NAVY
		sign.position = Vector3(0, 7.08, 0.42 * side)
		sign.rotation.y = 0.0 if side > 0.0 else PI
		gantry.add_child(sign)


func _dist_to_track(pos: Vector3) -> float:
	var best := 1e9
	for i in range(0, TRACK_SAMPLES, 4):
		var p: Vector3 = track_points[i]
		var dd := Vector2(pos.x - p.x, pos.z - p.z).length()
		if dd < best:
			best = dd
	return best


func _build_decorations() -> void:
	var decor := Node3D.new()
	add_child(decor)

	# Grass colour patches
	var patch_colors := ["#54a856", "#67c168", "#7cc46a", "#a9c95e"]
	for i in 90:
		var pos := Vector3(rng.randf_range(-185, 185), 0, rng.randf_range(-185, 185))
		if pos.length() > 182.0 or _dist_to_track(pos) < 17.0:
			continue
		var r := rng.randf_range(6.0, 16.0)
		_add_cylinder(decor, pos + Vector3(0, 0.02, 0), r, 0.05,
			Color.html(patch_colors[i % patch_colors.size()]), 7)

	# Tire stacks outside the corners
	for i in range(0, TRACK_SAMPLES, 16):
		for side in [-1.0, 1.0]:
			if rng.randf() < 0.45:
				continue
			var p: Vector3 = track_points[i]
			var n: Vector3 = track_normals[i]
			var pos: Vector3 = p + n * float(side) * (ROAD_HALF + 10.5)
			var col: Color = Color.html("#e63b2e") if (i / 16) % 2 == 0 else Color.html("#f5f5f5")
			_add_cylinder(decor, pos + Vector3(0, 0.35, 0), 0.85, 0.7, Color.html("#26282f"), 9)
			_add_cylinder(decor, pos + Vector3(0, 1.05, 0), 0.85, 0.7, col, 9)

	# Trees
	var placed := 0
	var guard := 0
	while placed < 130 and guard < 900:
		guard += 1
		var pos := Vector3(rng.randf_range(-185, 185), 0, rng.randf_range(-185, 185))
		if pos.length() > 180.0 or _dist_to_track(pos) < 16.0:
			continue
		placed += 1
		var s := rng.randf_range(0.8, 1.5)
		_add_cylinder(decor, pos + Vector3(0, 0.9 * s, 0), 0.32 * s, 1.8 * s, Color.html("#8a5a33"), 6)
		var greens := ["#2e8b47", "#37a24f", "#27803f", "#46b25e"]
		var green := Color.html(greens[placed % greens.size()])
		if placed % 3 == 0:
			# Round tree
			var sphere := SphereMesh.new()
			sphere.radius = 1.9 * s
			sphere.height = 3.4 * s
			sphere.radial_segments = 7
			sphere.rings = 5
			sphere.material = _mat(green)
			var inst := MeshInstance3D.new()
			inst.mesh = sphere
			inst.position = pos + Vector3(0, 3.4 * s, 0)
			decor.add_child(inst)
		else:
			_add_cone(decor, pos + Vector3(0, 3.1 * s, 0), 1.9 * s, 3.6 * s, green, 7)
			_add_cone(decor, pos + Vector3(0, 4.9 * s, 0), 1.3 * s, 2.8 * s, green, 7)

	# Houses and buildings
	var house_spots := [
		Vector3(-150, 0, -60), Vector3(-160, 0, -25), Vector3(-145, 0, 15),
		Vector3(150, 0, 55), Vector3(165, 0, 20), Vector3(40, 0, 150),
		Vector3(-30, 0, 155), Vector3(-95, 0, 140), Vector3(120, 0, -140),
		Vector3(155, 0, -105), Vector3(-140, 0, -135), Vector3(15, 0, -165),
	]
	var wall_colors := ["#f4e3c2", "#f7f0e6", "#f2c9a0", "#d9e6f2", "#f6d7d7"]
	var roof_colors := ["#c2452d", "#8a5a33", "#4a6b8a", "#a83a32"]
	for i in house_spots.size():
		var pos: Vector3 = house_spots[i]
		if _dist_to_track(pos) < 20.0:
			continue
		var house := Node3D.new()
		house.position = pos
		house.rotation.y = rng.randf_range(0.0, TAU)
		decor.add_child(house)
		var w := rng.randf_range(7.0, 11.0)
		var h := rng.randf_range(4.5, 7.0)
		_add_box(house, Vector3(0, h / 2.0, 0), Vector3(w, h, w * 0.85),
			Color.html(wall_colors[i % wall_colors.size()]))
		var roof := PrismMesh.new()
		roof.size = Vector3(w * 1.12, 3.2, w * 0.98)
		roof.material = _mat(Color.html(roof_colors[i % roof_colors.size()]))
		var roof_inst := MeshInstance3D.new()
		roof_inst.mesh = roof
		roof_inst.position = Vector3(0, h + 1.6, 0)
		house.add_child(roof_inst)
		_add_box(house, Vector3(0, 1.5, -w * 0.44), Vector3(1.6, 3.0, 0.2), Color.html("#6b4226"))

	# Grandstand near the start line
	var start := _point_at(14.0)
	var stand := Node3D.new()
	stand.position = start["pos"] + (start["normal"] as Vector3) * (ROAD_HALF + 17.0)
	stand.rotation.y = _yaw_of(start["tangent"]) + PI / 2.0
	decor.add_child(stand)
	for row in 4:
		_add_box(stand, Vector3(0, 1.0 + float(row) * 1.1, float(row) * 1.6),
			Vector3(30, 1.0, 1.7), Color.html("#dfe6ef") if row % 2 == 0 else Color.html("#b9c9dd"))
		for seat in 14:
			if rng.randf() < 0.3:
				continue
			var crowd_colors := ["#e63b2e", "#2e7fe6", "#ffd84d", "#2ec46a", "#f28bb4", "#ffffff"]
			_add_box(stand, Vector3(-13.0 + float(seat) * 2.0, 1.95 + float(row) * 1.1, float(row) * 1.6),
				Vector3(0.85, 0.95, 0.85), Color.html(crowd_colors[(seat + row) % crowd_colors.size()]))
	_add_box(stand, Vector3(-14.5, 5.5, 3.0), Vector3(0.6, 11, 0.6), Color.html("#8a94a6"))
	_add_box(stand, Vector3(14.5, 5.5, 3.0), Vector3(0.6, 11, 0.6), Color.html("#8a94a6"))
	var roof2 := _add_box(stand, Vector3(0, 11.2, 2.2), Vector3(32, 0.5, 10), Color.html("#2e7fe6"))
	roof2.rotation.x = 0.16

	# Distant green islands scattered over the sea
	for i in 18:
		var angle := TAU * float(i) / 18.0 + rng.randf_range(-0.12, 0.12)
		var dist := rng.randf_range(300.0, 460.0)
		var pos := Vector3(cos(angle) * dist, 0, sin(angle) * dist)
		var h := rng.randf_range(26.0, 62.0)
		var r := rng.randf_range(48.0, 95.0)
		_add_cylinder(decor, pos + Vector3(0, -0.3, 0), r * 1.12, 1.2, Color.html("#eed9a4"), 9)
		var green := Color.html("#3f9e57") if i % 2 == 0 else Color.html("#35934f")
		_add_cone(decor, pos + Vector3(0, h / 2.0 - 2.0, 0), r, h, green, 7)
		_add_cone(decor, pos + Vector3(r * 0.45, h * 0.28, r * 0.2), r * 0.55, h * 0.62, green, 7)

	# Pale sparkle patches on the water
	for i in 60:
		var angle := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(225.0, 520.0)
		var pos := Vector3(cos(angle) * dist, -0.48, sin(angle) * dist)
		_add_cylinder(decor, pos, rng.randf_range(6.0, 18.0), 0.06,
			Color.html("#57b7e6") if i % 2 == 0 else Color.html("#7cc8ee"), 7)

	# Lighthouses on the coast
	for spot in [Vector3(158, 0, -128), Vector3(-168, 0, 96)]:
		var light_house := Node3D.new()
		light_house.position = spot
		decor.add_child(light_house)
		_add_cylinder(light_house, Vector3(0, 0.4, 0), 4.2, 0.8, Color.html("#d8c9a3"), 9)
		for band in 4:
			_add_cylinder(light_house, Vector3(0, 2.2 + float(band) * 3.1, 0),
				2.5 - float(band) * 0.28, 3.1,
				Color.html("#ffffff") if band % 2 == 0 else Color.html("#e63b2e"), 10)
		_add_cylinder(light_house, Vector3(0, 15.0, 0), 1.7, 1.9, Color.html("#ffe9a3"), 8)
		_add_cone(light_house, Vector3(0, 17.2, 0), 2.3, 2.6, NAVY, 8)

	# A long bridge crossing the sea in the distance
	var bridge := Node3D.new()
	bridge.position = Vector3(0, 0, -285)
	decor.add_child(bridge)
	_add_box(bridge, Vector3(0, 13, 0), Vector3(430, 2.2, 9), Color.html("#dfe6ef"))
	_add_box(bridge, Vector3(0, 14.4, -4.2), Vector3(430, 0.7, 0.5), YELLOW)
	_add_box(bridge, Vector3(0, 14.4, 4.2), Vector3(430, 0.7, 0.5), YELLOW)
	for tx in [-120.0, 120.0]:
		_add_box(bridge, Vector3(tx, 26, -3.4), Vector3(3.2, 52, 3.2), Color.html("#f5f5f5"))
		_add_box(bridge, Vector3(tx, 26, 3.4), Vector3(3.2, 52, 3.2), Color.html("#f5f5f5"))
		_add_box(bridge, Vector3(tx, 44, 0), Vector3(3.0, 2.6, 10), Color.html("#f5f5f5"))
		for k in range(-5, 6):
			if k == 0:
				continue
			var cable := _add_box(bridge, Vector3(tx + float(k) * 19.0, 31.0 - absf(float(k)) * 2.4, 0),
				Vector3(0.35, 34.0 - absf(float(k)) * 3.4, 0.35), Color.html("#9fb6cc"))
			cable.rotation.z = float(k) * 0.09

	# Little sailboats on the water
	for i in 9:
		var angle := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(240.0, 400.0)
		var boat := Node3D.new()
		boat.position = Vector3(cos(angle) * dist, -0.2, sin(angle) * dist)
		boat.rotation.y = rng.randf_range(0.0, TAU)
		decor.add_child(boat)
		_add_box(boat, Vector3(0, 0.7, 0), Vector3(2.4, 1.1, 7.0), Color.html("#ffffff"))
		_add_box(boat, Vector3(0, 1.35, 0), Vector3(2.6, 0.35, 7.2), Color.html("#e63b2e"))
		_add_cylinder(boat, Vector3(0, 4.6, 0), 0.16, 7.0, Color.html("#8a5a33"), 6)
		var sail := PrismMesh.new()
		sail.size = Vector3(0.18, 5.6, 3.4)
		sail.material = _mat(Color.html("#ffffff"))
		var sail_inst := MeshInstance3D.new()
		sail_inst.mesh = sail
		sail_inst.position = Vector3(0, 4.9, 1.4)
		boat.add_child(sail_inst)

	# Clouds
	for i in 15:
		var cloud := Node3D.new()
		cloud.position = Vector3(rng.randf_range(-280, 280), rng.randf_range(52, 78), rng.randf_range(-280, 280))
		decor.add_child(cloud)
		clouds.append(cloud)
		var puffs := rng.randi_range(3, 5)
		for k in puffs:
			var sphere := SphereMesh.new()
			var r := rng.randf_range(4.0, 8.0)
			sphere.radius = r
			sphere.height = r * 1.15
			sphere.radial_segments = 7
			sphere.rings = 5
			sphere.material = _mat(Color.html("#ffffff"), true)
			var inst := MeshInstance3D.new()
			inst.mesh = sphere
			inst.position = Vector3(float(k) * 5.5 - float(puffs) * 2.5, rng.randf_range(-1, 1), rng.randf_range(-2, 2))
			cloud.add_child(inst)


func _build_car(color: Color, is_player := false) -> Dictionary:
	var root := Node3D.new()
	add_child(root)
	var body := Node3D.new()
	root.add_child(body)
	var dark := Color.html("#22252d")
	# Main body + nose + cabin
	_add_box(body, Vector3(0, 0.55, 0.25), Vector3(2.0, 0.62, 3.6), color)
	var nose := _add_box(body, Vector3(0, 0.42, -1.85), Vector3(1.85, 0.42, 1.1), color)
	nose.rotation.x = -0.13
	_add_box(body, Vector3(0, 0.98, 0.45), Vector3(1.55, 0.55, 1.7), color.darkened(0.18))
	_add_box(body, Vector3(0, 1.02, 0.32), Vector3(1.4, 0.42, 1.35), Color.html("#bfe8ff"))
	# Stripe, spoiler, lights
	_add_box(body, Vector3(0, 0.88, -0.9), Vector3(0.55, 0.08, 2.6), Color.html("#ffffff"))
	_add_box(body, Vector3(-0.75, 0.95, 1.95), Vector3(0.16, 0.55, 0.3), dark)
	_add_box(body, Vector3(0.75, 0.95, 1.95), Vector3(0.16, 0.55, 0.3), dark)
	_add_box(body, Vector3(0, 1.28, 2.0), Vector3(2.15, 0.14, 0.62), dark)
	_add_box(body, Vector3(-0.62, 0.52, -2.36), Vector3(0.5, 0.24, 0.1), Color.html("#fff6c9"), 0, true)
	_add_box(body, Vector3(0.62, 0.52, -2.36), Vector3(0.5, 0.24, 0.1), Color.html("#fff6c9"), 0, true)
	_add_box(body, Vector3(-0.62, 0.62, 2.07), Vector3(0.55, 0.22, 0.1), Color.html("#ff3b30"), 0, true)
	_add_box(body, Vector3(0.62, 0.62, 2.07), Vector3(0.55, 0.22, 0.1), Color.html("#ff3b30"), 0, true)
	if is_player:
		# White roof marker so the player car is easy to spot
		_add_box(body, Vector3(0, 1.32, 0.45), Vector3(0.7, 0.12, 0.9), Color.html("#ffffff"))
	# Wheels
	var wheels := []
	var wheel_positions := [
		Vector3(-0.98, 0.44, -1.45), Vector3(0.98, 0.44, -1.45),
		Vector3(-0.98, 0.44, 1.45), Vector3(0.98, 0.44, 1.45),
	]
	for wp in wheel_positions:
		var pivot := Node3D.new()
		pivot.position = wp
		root.add_child(pivot)
		var spin := Node3D.new()
		pivot.add_child(spin)
		var tire_mesh := CylinderMesh.new()
		tire_mesh.top_radius = 0.44
		tire_mesh.bottom_radius = 0.44
		tire_mesh.height = 0.36
		tire_mesh.radial_segments = 10
		tire_mesh.material = _mat(dark)
		var tire := MeshInstance3D.new()
		tire.mesh = tire_mesh
		tire.rotation.z = PI / 2.0
		spin.add_child(tire)
		var hub_mesh := CylinderMesh.new()
		hub_mesh.top_radius = 0.22
		hub_mesh.bottom_radius = 0.22
		hub_mesh.height = 0.4
		hub_mesh.radial_segments = 8
		hub_mesh.material = _mat(Color.html("#cfd6e4"))
		var hub := MeshInstance3D.new()
		hub.mesh = hub_mesh
		hub.rotation.z = PI / 2.0
		spin.add_child(hub)
		wheels.append({"pivot": pivot, "spin": spin})
	# Nitro flames
	var flames := []
	for fx in [-0.45, 0.45]:
		var flame := _add_cone(body, Vector3(fx, 0.42, 2.55), 0.24, 1.5, Color.html("#ff8c2e"), 7)
		flame.rotation.x = -PI / 2.0
		flame.material_override = _mat(Color.html("#ff8c2e"), true)
		flame.visible = false
		flames.append(flame)
	return {"node": root, "body": body, "wheels": wheels, "flames": flames, "color": color}


func _build_cars() -> void:
	player = _build_car(Color.html("#ffd21f"), true)
	rivals.clear()
	for def in RIVAL_DEFS:
		var car := _build_car(Color.html(def["color"]))
		car["name"] = def["name"]
		car["base_speed"] = def["speed"]
		car["progress"] = 0.0
		car["speed"] = 0.0
		car["lane"] = 0.0
		car["phase"] = rng.randf_range(0.0, TAU)
		car["finished"] = false
		car["finish_time"] = 0.0
		rivals.append(car)


func _place_car(car: Dictionary, pos: Vector3, yaw: float, steer: float, wheel_spin: float) -> void:
	var node: Node3D = car["node"]
	node.position = pos
	node.rotation.y = yaw
	var wheels: Array = car["wheels"]
	for i in wheels.size():
		var pivot: Node3D = wheels[i]["pivot"]
		var spin: Node3D = wheels[i]["spin"]
		pivot.rotation.y = steer * 0.42 if i < 2 else 0.0
		spin.rotation.x = wheel_spin


# ------------------------------------------------------------------------- HUD

func _make_label(parent: Control, text: String, size: int, pos: Vector2, color := Color.WHITE,
		align := HORIZONTAL_ALIGNMENT_LEFT, outline := 8) -> Label:
	var label := Label.new()
	label.text = text
	label.position = pos
	if jp_font != null:
		label.add_theme_font_override("font", jp_font)
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	if outline > 0:
		label.add_theme_color_override("font_outline_color", Color(0.02, 0.08, 0.18, 0.75))
		label.add_theme_constant_override("outline_size", outline)
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(label)
	return label


func _hud_chip(label: Label) -> void:
	var s := StyleBoxFlat.new()
	s.bg_color = NAVY_PANEL
	s.set_corner_radius_all(12)
	s.set_content_margin_all(6)
	label.add_theme_stylebox_override("normal", s)


func _panel_style(bg: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(22)
	s.content_margin_left = 30
	s.content_margin_right = 30
	s.content_margin_top = 16
	s.content_margin_bottom = 26
	s.shadow_color = Color(0.02, 0.08, 0.18, 0.35)
	s.shadow_size = 10
	s.shadow_offset = Vector2(0, 4)
	return s


func _make_button(parent: Control, text: String, rect: Rect2, font_size: int,
		bg: Color, font_color := Color.WHITE) -> Button:
	var button := Button.new()
	button.text = text
	button.position = rect.position
	button.size = rect.size
	button.focus_mode = Control.FOCUS_NONE
	if jp_font != null:
		button.add_theme_font_override("font", jp_font)
	button.add_theme_font_size_override("font_size", font_size)
	button.add_theme_color_override("font_color", font_color)
	button.add_theme_color_override("font_hover_color", font_color)
	button.add_theme_color_override("font_pressed_color", font_color)
	var normal := StyleBoxFlat.new()
	normal.bg_color = bg
	normal.set_corner_radius_all(14)
	normal.set_border_width_all(2)
	normal.border_color = Color(1, 1, 1, 0.55)
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = bg.lightened(0.18)
	button.add_theme_stylebox_override("normal", normal)
	button.add_theme_stylebox_override("hover", normal)
	button.add_theme_stylebox_override("pressed", pressed)
	parent.add_child(button)
	return button


func _card_top_line(parent: Control, color: Color, width: float) -> void:
	var line := ColorRect.new()
	line.color = color
	line.custom_minimum_size = Vector2(width, 10)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(line)


func _build_hud() -> void:
	hud_layer = CanvasLayer.new()
	add_child(hud_layer)
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_layer.add_child(root)

	# Position / lap chips (top left)
	pos_label = _make_label(root, "6位 / 6", 44, Vector2(20, 14), YELLOW, HORIZONTAL_ALIGNMENT_CENTER, 0)
	pos_label.size = Vector2(176, 62)
	_hud_chip(pos_label)
	lap_label = _make_label(root, "周回 1 / 3", 27, Vector2(20, 84), Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER, 0)
	lap_label.size = Vector2(176, 46)
	_hud_chip(lap_label)
	auto_label = _make_label(root, "", 19, Vector2(20, 138), Color.html("#9fe8ff"))
	auto_label.size = Vector2(220, 28)

	# Time / best lap chips (top center)
	time_label = _make_label(root, "タイム 0:00.0", 30, Vector2(416, 12), Color.WHITE,
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	time_label.size = Vector2(320, 50)
	_hud_chip(time_label)
	best_label = _make_label(root, "ベスト周 --:--.-", 22, Vector2(446, 68), Color.html("#ffe9a3"),
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	best_label.size = Vector2(260, 38)
	_hud_chip(best_label)

	wrong_way_label = _make_label(root, "逆走中！", 42, Vector2(376, 128), Color.html("#ff5a4d"),
		HORIZONTAL_ALIGNMENT_CENTER)
	wrong_way_label.size = Vector2(400, 58)
	wrong_way_label.visible = false
	banner_label = _make_label(root, "", 62, Vector2(276, 180), YELLOW, HORIZONTAL_ALIGNMENT_CENTER)
	banner_label.size = Vector2(600, 92)
	countdown_label = _make_label(root, "", 140, Vector2(326, 200), Color.WHITE,
		HORIZONTAL_ALIGNMENT_CENTER)
	countdown_label.size = Vector2(500, 200)

	# Speed + boost gauge (bottom right, clear of the driving buttons)
	speed_label = _make_label(root, "0 km/h", 44, Vector2(884, 408), Color.WHITE,
		HORIZONTAL_ALIGNMENT_RIGHT, 0)
	speed_label.size = Vector2(248, 56)
	_hud_chip(speed_label)
	var nitro_caption := _make_label(root, "ブースト", 20, Vector2(884, 520), Color.html("#9fe8ff"),
		HORIZONTAL_ALIGNMENT_LEFT, 0)
	nitro_caption.size = Vector2(100, 30)
	nitro_bar = ProgressBar.new()
	nitro_bar.position = Vector2(884, 552)
	nitro_bar.size = Vector2(248, 22)
	nitro_bar.min_value = 0
	nitro_bar.max_value = 100
	nitro_bar.value = nitro
	nitro_bar.show_percentage = false
	nitro_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bar_bg := StyleBoxFlat.new()
	bar_bg.bg_color = Color(0.02, 0.08, 0.18, 0.6)
	bar_bg.set_corner_radius_all(9)
	bar_bg.set_border_width_all(2)
	bar_bg.border_color = Color(1, 1, 1, 0.5)
	var bar_fill := StyleBoxFlat.new()
	bar_fill.bg_color = YELLOW
	bar_fill.set_corner_radius_all(9)
	nitro_bar.add_theme_stylebox_override("background", bar_bg)
	nitro_bar.add_theme_stylebox_override("fill", bar_fill)
	root.add_child(nitro_bar)

	# Minimap (normalized track outline)
	minimap = Minimap.new()
	minimap.position = Vector2(968, 64)
	minimap.size = Vector2(164, 164)
	minimap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var min_x := 1e9
	var max_x := -1e9
	var min_z := 1e9
	var max_z := -1e9
	for p in track_points:
		min_x = minf(min_x, p.x)
		max_x = maxf(max_x, p.x)
		min_z = minf(min_z, p.z)
		max_z = maxf(max_z, p.z)
	var pts := PackedVector2Array()
	for i in range(0, TRACK_SAMPLES, 4):
		var p: Vector3 = track_points[i]
		pts.append(Vector2(
			0.06 + 0.88 * (p.x - min_x) / (max_x - min_x),
			0.06 + 0.88 * (p.z - min_z) / (max_z - min_z)))
	pts.append(pts[0])
	minimap.points = pts
	minimap.set_meta("bounds", Vector4(min_x, max_x, min_z, max_z))
	root.add_child(minimap)

	race_hud = [pos_label, lap_label, time_label, best_label, speed_label, nitro_bar,
		minimap, auto_label, nitro_caption]
	# Pause + reset buttons (top right)
	var reset_btn := _make_button(root, "復帰", Rect2(884, 12, 96, 44), 22, NAVY_PANEL)
	reset_btn.pressed.connect(func() -> void:
		if state == State.RACING:
			_reset_to_track())
	touch_controls.append(reset_btn)
	var pause_btn := _make_button(root, "一時停止", Rect2(990, 12, 142, 44), 22, NAVY_PANEL)
	pause_btn.pressed.connect(_on_pause_button)
	touch_controls.append(pause_btn)

	# Touch driving buttons
	var btn_defs := [
		["left", "<", Rect2(24, 516, 104, 104)],
		["right", ">", Rect2(144, 516, 104, 104)],
		["brake", "ブレーキ", Rect2(648, 528, 104, 92)],
		["nitro", "ブースト", Rect2(764, 440, 104, 80)],
		["gas", "アクセル", Rect2(764, 528, 104, 92)],
	]
	for def in btn_defs:
		var b := _make_button(root, def[1], def[2], 34 if def[1].length() == 1 else 21,
			Color(0.04, 0.14, 0.30, 0.55))
		var flag: String = def[0]
		b.button_down.connect(func() -> void: touch_flags[flag] = true)
		b.button_up.connect(func() -> void: touch_flags[flag] = false)
		touch_controls.append(b)

	# Title card: white rounded card with a yellow top line, like the reference.
	title_panel = PanelContainer.new()
	title_panel.position = Vector2(266, 66)
	title_panel.size = Vector2(620, 492)
	title_panel.add_theme_stylebox_override("panel", _panel_style(Color(1, 1, 1, 0.97)))
	root.add_child(title_panel)
	var tv := VBoxContainer.new()
	tv.add_theme_constant_override("separation", 10)
	title_panel.add_child(tv)
	_card_top_line(tv, YELLOW, 560)
	var title := _make_label(tv, "瀬戸内グランプリ", 56, Vector2.ZERO, NAVY,
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	title.custom_minimum_size = Vector2(560, 78)
	var sub := _make_label(tv, "海と島々を駆け抜ける 3周のスプリントレース", 24, Vector2.ZERO,
		Color.html("#1d6fb8"), HORIZONTAL_ALIGNMENT_CENTER, 0)
	sub.custom_minimum_size = Vector2(560, 38)
	var desc := _make_label(tv,
		"ライバル5台と競いながら、瀬戸内のコースを3周しよう。\nカーブで減速し、直線でブーストを使いこなすのが勝利の鍵だ。",
		20, Vector2.ZERO, Color.html("#33475e"), HORIZONTAL_ALIGNMENT_CENTER, 0)
	desc.custom_minimum_size = Vector2(560, 64)
	var help := _make_label(tv,
		"操作: ← → / A・D ハンドル、↑ / W アクセル、↓ / S ブレーキ\nShift / Space ブースト、R コース復帰、P 一時停止\nスマホは画面のボタンで操作できます",
		19, Vector2.ZERO, Color.html("#5a6f86"), HORIZONTAL_ALIGNMENT_CENTER, 0)
	help.custom_minimum_size = Vector2(560, 84)
	title_best_label = _make_label(tv, "ベスト周 --:--.-", 21, Vector2.ZERO, Color.html("#b8860b"),
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	title_best_label.custom_minimum_size = Vector2(560, 32)
	var start_btn := _make_button(tv, "レース開始", Rect2(0, 0, 560, 74), 34, YELLOW, NAVY)
	start_btn.custom_minimum_size = Vector2(560, 74)
	start_btn.pressed.connect(func() -> void: start_race(false))
	sound_btn = _make_button(tv, "音: オン", Rect2(0, 0, 560, 48), 22,
		Color.html("#dceefb"), NAVY)
	sound_btn.custom_minimum_size = Vector2(560, 48)
	sound_btn.pressed.connect(func() -> void:
		_set_sound(not sound_on)
		_play_sound("click"))

	# Pause modal: white rounded card with a red top line.
	pause_panel = PanelContainer.new()
	pause_panel.position = Vector2(356, 116)
	pause_panel.size = Vector2(440, 400)
	pause_panel.add_theme_stylebox_override("panel", _panel_style(Color(1, 1, 1, 0.97)))
	root.add_child(pause_panel)
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 14)
	pause_panel.add_child(pv)
	_card_top_line(pv, Color.html("#e63b2e"), 380)
	var paused_label := _make_label(pv, "一時停止", 44, Vector2.ZERO, NAVY,
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	paused_label.custom_minimum_size = Vector2(380, 62)
	var resume_btn := _make_button(pv, "レースに戻る", Rect2(0, 0, 380, 64), 28, YELLOW, NAVY)
	resume_btn.custom_minimum_size = Vector2(380, 64)
	resume_btn.pressed.connect(toggle_pause)
	var restart_btn := _make_button(pv, "最初からやり直す", Rect2(0, 0, 380, 60), 25,
		Color.html("#dceefb"), NAVY)
	restart_btn.custom_minimum_size = Vector2(380, 60)
	restart_btn.pressed.connect(func() -> void: start_race(false))
	var pause_title_btn := _make_button(pv, "タイトルへ", Rect2(0, 0, 380, 60), 25,
		Color.html("#dceefb"), NAVY)
	pause_title_btn.custom_minimum_size = Vector2(380, 60)
	pause_title_btn.pressed.connect(_back_to_title)
	pause_panel.visible = false

	# Finish card
	finish_panel = PanelContainer.new()
	finish_panel.position = Vector2(316, 116)
	finish_panel.size = Vector2(520, 416)
	finish_panel.add_theme_stylebox_override("panel", _panel_style(Color(1, 1, 1, 0.97)))
	root.add_child(finish_panel)
	var fv := VBoxContainer.new()
	fv.add_theme_constant_override("separation", 12)
	finish_panel.add_child(fv)
	_card_top_line(fv, YELLOW, 460)
	finish_title = _make_label(fv, "ゴール！", 52, Vector2.ZERO, NAVY, HORIZONTAL_ALIGNMENT_CENTER, 0)
	finish_title.custom_minimum_size = Vector2(460, 72)
	finish_detail = _make_label(fv, "", 26, Vector2.ZERO, Color.html("#33475e"),
		HORIZONTAL_ALIGNMENT_CENTER, 0)
	finish_detail.custom_minimum_size = Vector2(460, 118)
	var again_btn := _make_button(fv, "もう一度レース", Rect2(0, 0, 460, 68), 30, YELLOW, NAVY)
	again_btn.custom_minimum_size = Vector2(460, 68)
	again_btn.pressed.connect(func() -> void: start_race(false))
	var finish_title_btn := _make_button(fv, "タイトルへ", Rect2(0, 0, 460, 56), 24,
		Color.html("#dceefb"), NAVY)
	finish_title_btn.custom_minimum_size = Vector2(460, 56)
	finish_title_btn.pressed.connect(_back_to_title)
	finish_panel.visible = false


# ----------------------------------------------------------------------- audio

func _build_audio() -> void:
	for i in 6:
		var p := AudioStreamPlayer.new()
		add_child(p)
		audio_players.append(p)
	engine_player = AudioStreamPlayer.new()
	engine_player.volume_db = -20.0
	add_child(engine_player)
	sounds["beep"] = _make_tone([Vector2(660.0, 0.14)], 0.4)
	sounds["go"] = _make_tone([Vector2(990.0, 0.4)], 0.45)
	sounds["lap"] = _make_tone([Vector2(880.0, 0.1), Vector2(1174.0, 0.16)], 0.4)
	sounds["click"] = _make_tone([Vector2(720.0, 0.06)], 0.3)
	sounds["bump"] = _make_tone([Vector2(120.0, 0.16)], 0.55)
	sounds["nitro"] = _make_tone([Vector2(420.0, 0.09), Vector2(640.0, 0.09), Vector2(920.0, 0.14)], 0.32)
	sounds["finish"] = _make_tone([
		Vector2(523.0, 0.14), Vector2(659.0, 0.14), Vector2(784.0, 0.14),
		Vector2(1046.0, 0.42)], 0.45)
	engine_player.stream = _make_engine_loop()


func _make_tone(notes: Array, volume: float) -> AudioStreamWAV:
	var sample_rate := 22050
	var total := 0.0
	for note in notes:
		total += (note as Vector2).y
	var data := PackedByteArray()
	data.resize(int(total * float(sample_rate)))
	var cursor := 0
	for note in notes:
		var freq := (note as Vector2).x
		var count := int((note as Vector2).y * float(sample_rate))
		for i in count:
			if cursor >= data.size():
				break
			var t := float(i) / float(sample_rate)
			var envelope := minf(float(i) / 220.0, 1.0) * (1.0 - float(i) / float(count) * 0.65)
			var value := sin(TAU * freq * t) + 0.3 * sin(TAU * freq * 2.0 * t)
			data[cursor] = int(clampf(128.0 + value * volume * envelope * 92.0, 1.0, 254.0))
			cursor += 1
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_8_BITS
	stream.mix_rate = sample_rate
	stream.stereo = false
	stream.data = data
	return stream


func _make_engine_loop() -> AudioStreamWAV:
	var sample_rate := 22050
	var count := sample_rate / 2
	var data := PackedByteArray()
	data.resize(count)
	for i in count:
		var t := float(i) / float(sample_rate)
		# 90 Hz sawtooth-ish hum; integer cycles in 0.5 s so the loop is seamless.
		var phase := fmod(90.0 * t, 1.0)
		var value := (phase * 2.0 - 1.0) * 0.55 + sin(TAU * 180.0 * t) * 0.3
		data[i] = int(clampf(128.0 + value * 52.0, 1.0, 254.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_8_BITS
	stream.mix_rate = sample_rate
	stream.stereo = false
	stream.data = data
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = count
	return stream


func _play_sound(sound_name: String, pitch := 1.0) -> void:
	if not sound_on or not sounds.has(sound_name):
		return
	var p: AudioStreamPlayer = audio_players[audio_index]
	audio_index = (audio_index + 1) % audio_players.size()
	p.stream = sounds[sound_name]
	p.pitch_scale = pitch
	p.play()


# ------------------------------------------------------------------ race logic

func _reset_grid() -> void:
	# Grid slots behind the start line, two columns.
	var slots := [
		{"progress": -34.0, "lane": 3.0},   # player, back of the grid
		{"progress": -10.0, "lane": -3.0},
		{"progress": -16.0, "lane": 3.0},
		{"progress": -22.0, "lane": -3.0},
		{"progress": -28.0, "lane": 3.0},
		{"progress": -34.0, "lane": -3.0},
	]
	player_progress = slots[0]["progress"]
	var at := _point_at(player_progress)
	player_pos = at["pos"] + (at["normal"] as Vector3) * slots[0]["lane"]
	player_yaw = _yaw_of(at["tangent"])
	player_speed = 0.0
	player_steer = 0.0
	player_lap = 1
	player_prev_s = _wrap_distance(player_progress)
	player_nearest_idx = int(player_prev_s / track_length * TRACK_SAMPLES) % TRACK_SAMPLES
	player_lateral = slots[0]["lane"]
	nitro = 50.0
	nitro_active = false
	player_finished = false
	finish_position = 0
	for i in rivals.size():
		var r: Dictionary = rivals[i]
		r["progress"] = slots[i + 1]["progress"]
		r["lane"] = slots[i + 1]["lane"]
		r["speed"] = 0.0
		r["finished"] = false
		r["finish_time"] = 0.0
		_update_rival_transform(r, 0.0)
	_place_car(player, player_pos, player_yaw, 0.0, 0.0)
	race_time = 0.0
	lap_time = 0.0
	best_lap = 0.0
	last_lap = 0.0
	banner_timer = 0.0
	bump_cooldown = 0.0
	_snap_camera()


func _show_title() -> void:
	state = State.TITLE
	title_panel.visible = true
	pause_panel.visible = false
	finish_panel.visible = false
	countdown_label.text = ""
	banner_label.text = ""
	for el in race_hud:
		(el as Control).visible = false
	for el in touch_controls:
		(el as Control).visible = false
	if engine_player.playing:
		engine_player.stop()
	if title_best_label != null:
		title_best_label.text = "ベスト周 " + (_format_time(session_best_lap)
			if session_best_lap > 0.0 else "--:--.-")
	_update_hud()


func _back_to_title() -> void:
	_play_sound("click")
	_reset_grid()
	_show_title()


func start_race(skip_countdown: bool) -> void:
	_reset_grid()
	title_panel.visible = false
	pause_panel.visible = false
	finish_panel.visible = false
	for el in race_hud:
		(el as Control).visible = true
	for el in touch_controls:
		(el as Control).visible = true
	_play_sound("click")
	if skip_countdown:
		state = State.RACING
		countdown_label.text = ""
		engine_player.play()
	else:
		state = State.COUNTDOWN
		countdown = 3.999
		countdown_last_int = 4
		countdown_label.text = "3"
	_update_hud()


func toggle_pause() -> void:
	if state == State.RACING or state == State.COUNTDOWN:
		state = State.PAUSED
		pause_panel.visible = true
		if engine_player.playing:
			engine_player.stop()
	elif state == State.PAUSED:
		state = State.RACING
		pause_panel.visible = false
		engine_player.play()
		_play_sound("click")


func _on_pause_button() -> void:
	if state == State.RACING or state == State.PAUSED or state == State.COUNTDOWN:
		toggle_pause()


func _reset_to_track() -> void:
	var at := _point_at(player_progress)
	player_pos = at["pos"]
	player_yaw = _yaw_of(at["tangent"])
	player_speed = 10.0
	player_prev_s = _wrap_distance(player_progress)
	player_nearest_idx = int(player_prev_s / track_length * TRACK_SAMPLES) % TRACK_SAMPLES
	player_lateral = 0.0
	_place_car(player, player_pos, player_yaw, 0.0, 0.0)
	_snap_camera()
	_play_sound("click")


func _finish_race() -> void:
	state = State.FINISHED
	player_finished = true
	finish_position = _current_position()
	if engine_player.playing:
		engine_player.stop()
	_play_sound("finish")
	_note_best_lap(best_lap)
	finish_title.text = "ゴール！ %d位" % finish_position
	var best_text := _format_time(best_lap) if best_lap > 0.0 else "--:--.-"
	finish_detail.text = "順位: %d位 / 6\nタイム: %s\nベスト周: %s" % [
		finish_position, _format_time(race_time), best_text]
	finish_panel.visible = true
	for flame in player["flames"]:
		(flame as MeshInstance3D).visible = false


func _ordinal(n: int) -> String:
	match n:
		1: return "1st"
		2: return "2nd"
		3: return "3rd"
		_: return str(n) + "th"


func _format_time(t: float) -> String:
	var minutes := int(t) / 60
	var seconds := t - float(minutes * 60)
	return "%d:%04.1f" % [minutes, seconds]


func _current_position() -> int:
	var pos := 1
	for r in rivals:
		if r["progress"] > player_progress:
			pos += 1
	return pos


func _show_banner(text: String) -> void:
	banner_label.text = text
	banner_timer = 2.2


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		match key.physical_keycode:
			KEY_ENTER, KEY_KP_ENTER:
				if state == State.TITLE or state == State.FINISHED:
					start_race(false)
			KEY_P, KEY_ESCAPE:
				_on_pause_button()
			KEY_R:
				if state == State.RACING:
					_reset_to_track()
			KEY_T:
				auto_accel = not auto_accel
				_play_sound("click")
			KEY_M:
				_set_sound(not sound_on)


func _read_input() -> Dictionary:
	var left: bool = Input.is_physical_key_pressed(KEY_LEFT) or Input.is_physical_key_pressed(KEY_A) \
		or touch_flags["left"]
	var right: bool = Input.is_physical_key_pressed(KEY_RIGHT) or Input.is_physical_key_pressed(KEY_D) \
		or touch_flags["right"]
	var gas: bool = Input.is_physical_key_pressed(KEY_UP) or Input.is_physical_key_pressed(KEY_W) \
		or touch_flags["gas"] or auto_accel
	var brake: bool = Input.is_physical_key_pressed(KEY_DOWN) or Input.is_physical_key_pressed(KEY_S) \
		or touch_flags["brake"]
	var boost: bool = Input.is_physical_key_pressed(KEY_SPACE) or Input.is_physical_key_pressed(KEY_SHIFT) \
		or touch_flags["nitro"]
	if test_override.has("gas"):
		gas = test_override["gas"]
	if test_override.has("left"):
		left = test_override["left"]
	if test_override.has("right"):
		right = test_override["right"]
	return {"left": left, "right": right, "gas": gas, "brake": brake, "nitro": boost}


func _physics_process(delta: float) -> void:
	elapsed += delta
	for cloud in clouds:
		var c := cloud as Node3D
		c.position.x += delta * 1.6
		if c.position.x > 320.0:
			c.position.x = -320.0
	if banner_timer > 0.0:
		banner_timer -= delta
		if banner_timer <= 0.0:
			banner_label.text = ""
	if bump_cooldown > 0.0:
		bump_cooldown -= delta

	match state:
		State.COUNTDOWN:
			countdown -= delta
			var shown := int(ceil(countdown))
			if shown != countdown_last_int and shown >= 1:
				countdown_last_int = shown
				countdown_label.text = str(shown)
				_play_sound("beep")
			if countdown <= 0.0:
				state = State.RACING
				countdown_label.text = "スタート！"
				banner_timer = 0.9
				_play_sound("go")
				engine_player.play()
		State.RACING:
			race_time += delta
			lap_time += delta
			_update_player(delta)
			_update_rivals(delta)
			if countdown_label.text == "スタート！" and banner_timer <= 0.0:
				countdown_label.text = ""
		State.FINISHED:
			# Coast to a stop behind the result panel.
			player_speed = move_toward(player_speed, 0.0, 14.0 * delta)
			player_pos += _forward_of(player_yaw) * player_speed * delta
			_place_car(player, player_pos, player_yaw, 0.0, elapsed * player_speed)
		_:
			pass
	_update_hud()


func _update_player(delta: float) -> void:
	var input := _read_input()
	var steer_target := 0.0
	if input["left"]:
		steer_target += 1.0
	if input["right"]:
		steer_target -= 1.0
	player_steer = move_toward(player_steer, steer_target, delta * 5.5)

	var offroad := absf(player_lateral) > ROAD_HALF + 0.6
	var want_nitro: bool = input["nitro"] and nitro > 0.5 and player_speed > 4.0
	if want_nitro and not nitro_active:
		_play_sound("nitro")
	nitro_active = want_nitro
	var top_speed := NITRO_MAX_SPEED if nitro_active else MAX_SPEED
	if offroad:
		top_speed = minf(top_speed, 21.0)

	if input["gas"]:
		var accel := 21.0 * clampf(1.0 - player_speed / (top_speed * 1.12), 0.12, 1.0)
		if nitro_active:
			accel += 17.0
		player_speed += accel * delta
	if input["brake"]:
		if player_speed > 0.6:
			player_speed -= 36.0 * delta
		else:
			player_speed = maxf(player_speed - 13.0 * delta, REVERSE_MAX)
	# Drag / rolling resistance
	player_speed -= player_speed * (0.16 if offroad else 0.055) * delta
	if not input["gas"] and not input["brake"]:
		player_speed = move_toward(player_speed, 0.0, 4.5 * delta)
	player_speed = clampf(player_speed, REVERSE_MAX, NITRO_MAX_SPEED)
	if player_speed > top_speed:
		player_speed = move_toward(player_speed, top_speed, 9.0 * delta)

	if nitro_active:
		nitro = maxf(nitro - 36.0 * delta, 0.0)
	elif not offroad and player_speed > 12.0:
		nitro = minf(nitro + 5.0 * delta, 100.0)

	var speed_factor := clampf(absf(player_speed) / 15.0, 0.0, 1.0)
	var high_speed_damp := 1.0 - clampf(absf(player_speed) / 75.0, 0.0, 0.42)
	player_yaw += player_steer * 1.62 * speed_factor * high_speed_damp \
		* signf(player_speed if player_speed != 0.0 else 1.0) * delta
	player_pos += _forward_of(player_yaw) * player_speed * delta
	player_pos.y = 0.0

	_update_player_progress()
	_collide_with_rivals()

	# Soft outer boundary so the car cannot wander off forever.
	if absf(player_lateral) > ROAD_HALF + 9.0:
		var at := _point_at(player_progress)
		var n: Vector3 = at["normal"]
		player_pos = at["pos"] + n * signf(player_lateral) * (ROAD_HALF + 9.0)
		player_speed = minf(player_speed, 17.0)

	# Body roll / pitch and nitro flames
	var body: Node3D = player["body"]
	body.rotation.z = lerpf(body.rotation.z, -player_steer * speed_factor * 0.07, delta * 6.0)
	body.rotation.x = lerpf(body.rotation.x, -0.03 if nitro_active else 0.0, delta * 5.0)
	for flame in player["flames"]:
		var f := flame as MeshInstance3D
		f.visible = nitro_active
		if nitro_active:
			var flicker := 0.85 + 0.35 * sin(elapsed * 47.0)
			f.scale = Vector3(1.0, flicker, 1.0)
	_place_car(player, player_pos, player_yaw, player_steer, elapsed * player_speed * 2.2)

	if engine_player.playing:
		engine_player.pitch_scale = 0.72 + clampf(absf(player_speed) / MAX_SPEED, 0.0, 1.35) * 1.55


func _update_player_progress() -> void:
	# Find the nearest centerline sample near the previous one.
	var best_idx := player_nearest_idx
	var best_d := 1e18
	for offset in range(-48, 49):
		var idx := (player_nearest_idx + offset + TRACK_SAMPLES) % TRACK_SAMPLES
		var p: Vector3 = track_points[idx]
		var dd := Vector2(player_pos.x - p.x, player_pos.z - p.z).length_squared()
		if dd < best_d:
			best_d = dd
			best_idx = idx
	player_nearest_idx = best_idx
	var s: float = track_cum[best_idx]
	var delta_s := s - player_prev_s
	if delta_s > track_length / 2.0:
		delta_s -= track_length
	elif delta_s < -track_length / 2.0:
		delta_s += track_length
	# Ignore wild jumps (teleports in tests set prev_s themselves).
	if absf(delta_s) < 30.0:
		player_progress += delta_s
	player_prev_s = s
	var center: Vector3 = track_points[best_idx]
	var normal: Vector3 = track_normals[best_idx]
	player_lateral = (player_pos - center).dot(normal)

	var lap_now := clampi(int(floor(player_progress / track_length)) + 1, 1, TOTAL_LAPS)
	if lap_now > player_lap and state == State.RACING:
		player_lap = lap_now
		last_lap = lap_time
		lap_time = 0.0
		if best_lap == 0.0 or last_lap < best_lap:
			best_lap = last_lap
		_play_sound("lap")
		_note_best_lap(best_lap)
		if player_lap == TOTAL_LAPS:
			_show_banner("最終ラップ！")
		else:
			_show_banner("%d周目！" % player_lap)
	if player_progress >= track_length * TOTAL_LAPS and state == State.RACING:
		last_lap = lap_time
		if best_lap == 0.0 or last_lap < best_lap:
			best_lap = last_lap
		_finish_race()


func _collide_with_rivals() -> void:
	for r in rivals:
		var rpos: Vector3 = (r["node"] as Node3D).position
		var diff := player_pos - rpos
		diff.y = 0.0
		var dist := diff.length()
		if dist > 0.01 and dist < 2.7:
			player_pos = rpos + diff.normalized() * 2.7
			player_pos.y = 0.0
			if player_speed > r["speed"]:
				player_speed = lerpf(player_speed, r["speed"], 0.55)
			r["speed"] = minf(r["speed"] + 2.0, r["base_speed"] + 3.0)
			if bump_cooldown <= 0.0:
				bump_cooldown = 0.5
				_play_sound("bump")


func _update_rivals(delta: float) -> void:
	for r in rivals:
		var target: float = r["base_speed"]
		# Slow down for curves ahead.
		var ahead := _point_at(r["progress"] + 26.0)
		var here := _point_at(r["progress"])
		var curve: float = (here["tangent"] as Vector3).angle_to(ahead["tangent"])
		target *= clampf(1.0 - curve * 0.85, 0.52, 1.0)
		# Gentle rubber-banding keeps the pack interesting.
		var gap: float = r["progress"] - player_progress
		if gap > 90.0:
			target *= 0.94
		elif gap < -90.0:
			target *= 1.05
		var accel: float = 13.0 if r["speed"] < target else 26.0
		r["speed"] = move_toward(r["speed"], target, accel * delta)
		r["progress"] += r["speed"] * delta
		if not r["finished"] and r["progress"] >= track_length * TOTAL_LAPS:
			r["finished"] = true
			r["finish_time"] = race_time
		_update_rival_transform(r, delta)


func _update_rival_transform(r: Dictionary, delta: float) -> void:
	var at := _point_at(r["progress"])
	var lane: float = r["lane"] + sin(elapsed * 0.35 + r["phase"]) * 1.6
	lane = clampf(lane, -ROAD_HALF + 1.6, ROAD_HALF - 1.6)
	var pos: Vector3 = at["pos"] + (at["normal"] as Vector3) * lane
	var yaw: float = _yaw_of(at["tangent"])
	var body: Node3D = r["body"]
	body.rotation.z = sin(elapsed * 2.1 + r["phase"]) * 0.02
	_place_car(r, pos, yaw, 0.0, elapsed * r["speed"] * 2.2)


# ---------------------------------------------------------------------- camera

func _snap_camera() -> void:
	var back := _forward_of(player_yaw)
	cam_pos = player_pos - back * 13.5 + Vector3(0, 6.2, 0)
	camera.position = cam_pos
	camera.look_at(player_pos + back * 9.0 + Vector3(0, 1.4, 0), Vector3.UP)


func _process(delta: float) -> void:
	if camera == null:
		return
	if state == State.TITLE:
		title_angle += delta * 0.22
		var center := player_pos
		cam_pos = center + Vector3(sin(title_angle) * 17.0, 6.5, cos(title_angle) * 17.0)
		camera.position = cam_pos
		camera.look_at(center + Vector3(0, 1.2, 0), Vector3.UP)
		camera.fov = 62.0
		return
	var back := _forward_of(player_yaw)
	var dist := 13.5 + clampf(player_speed, 0.0, NITRO_MAX_SPEED) * 0.045
	var desired := player_pos - back * dist + Vector3(0, 6.2, 0)
	var k := 1.0 - exp(-delta * 4.2)
	cam_pos = cam_pos.lerp(desired, k)
	camera.position = cam_pos
	camera.look_at(player_pos + back * 10.0 + Vector3(0, 1.5, 0), Vector3.UP)
	var target_fov := 76.0 if nitro_active else 68.0
	camera.fov = lerpf(camera.fov, target_fov, delta * 3.5)


func _update_hud() -> void:
	if pos_label == null:
		return
	pos_label.text = "%d位 / 6" % _current_position()
	lap_label.text = "周回 %d / %d" % [player_lap, TOTAL_LAPS]
	time_label.text = "タイム " + _format_time(race_time)
	var shown_best := best_lap if best_lap > 0.0 else session_best_lap
	best_label.text = "ベスト周 " + (_format_time(shown_best) if shown_best > 0.0 else "--:--.-")
	speed_label.text = "%d km/h" % int(round(absf(player_speed) * 3.6))
	nitro_bar.value = nitro
	auto_label.text = "オートアクセル ON" if auto_accel else ""
	var tangent: Vector3 = track_tangents[player_nearest_idx]
	wrong_way_label.visible = state == State.RACING and player_speed > 6.0 \
		and _forward_of(player_yaw).dot(tangent) < -0.35
	# Minimap dots
	var bounds: Vector4 = minimap.get_meta("bounds")
	var dots := []
	for r in rivals:
		var rp: Vector3 = (r["node"] as Node3D).position
		dots.append({
			"pos": Vector2(0.06 + 0.88 * (rp.x - bounds.x) / (bounds.y - bounds.x),
				0.06 + 0.88 * (rp.z - bounds.z) / (bounds.w - bounds.z)),
			"color": r["color"], "big": false,
		})
	dots.append({
		"pos": Vector2(0.06 + 0.88 * (player_pos.x - bounds.x) / (bounds.y - bounds.x),
			0.06 + 0.88 * (player_pos.z - bounds.z) / (bounds.w - bounds.z)),
		"color": Color.WHITE, "big": true,
	})
	minimap.dots = dots
	minimap.queue_redraw()


# ------------------------------------------------------- automated verification

func _teleport_player(progress: float, speed: float) -> void:
	player_progress = progress
	var at := _point_at(progress)
	player_pos = at["pos"]
	player_yaw = _yaw_of(at["tangent"])
	player_speed = speed
	player_prev_s = _wrap_distance(progress)
	player_nearest_idx = int(player_prev_s / track_length * TRACK_SAMPLES) % TRACK_SAMPLES
	player_lateral = 0.0
	_place_car(player, player_pos, player_yaw, 0.0, 0.0)
	_snap_camera()


func _run_selftest() -> void:
	await get_tree().physics_frame
	await get_tree().physics_frame
	start_race(true)
	if state != State.RACING:
		_selftest_fail("state is not RACING after start")
		return
	var start_pos := player_pos
	var rival_progress_before: float = rivals[0]["progress"]
	test_override["gas"] = true
	for i in 110:
		await get_tree().physics_frame
	if player_speed < 8.0:
		_selftest_fail("player did not accelerate (speed=%f)" % player_speed)
		return
	if player_pos.distance_to(start_pos) < 12.0:
		_selftest_fail("player did not move forward")
		return
	if rivals[0]["progress"] < rival_progress_before + 8.0:
		_selftest_fail("rival did not advance along the track")
		return
	# Lap crossing
	_teleport_player(track_length - 20.0, 40.0)
	for i in 70:
		await get_tree().physics_frame
		if player_lap >= 2:
			break
	if player_lap < 2:
		_selftest_fail("lap did not advance after crossing the start line")
		return
	# Pause / resume
	toggle_pause()
	if state != State.PAUSED:
		_selftest_fail("pause did not engage")
		return
	toggle_pause()
	if state != State.RACING:
		_selftest_fail("pause did not release")
		return
	# Reset to track
	var at := _point_at(player_progress)
	player_pos = at["pos"] + (at["normal"] as Vector3) * 22.0
	_reset_to_track()
	if absf(player_lateral) > 0.5:
		_selftest_fail("reset did not put the car back on the track")
		return
	# Finish after 3 laps
	_teleport_player(track_length * TOTAL_LAPS - 20.0, 40.0)
	player_lap = TOTAL_LAPS
	for i in 80:
		await get_tree().physics_frame
		if state == State.FINISHED:
			break
	if state != State.FINISHED:
		_selftest_fail("race did not finish after 3 laps")
		return
	if finish_position < 1 or finish_position > 6:
		_selftest_fail("finish position out of range")
		return
	# Sound toggle and back-to-title
	_set_sound(false)
	if not AudioServer.is_bus_mute(0):
		_selftest_fail("sound off did not mute the audio bus")
		return
	_set_sound(true)
	if AudioServer.is_bus_mute(0):
		_selftest_fail("sound on did not unmute the audio bus")
		return
	_back_to_title()
	if state != State.TITLE or not title_panel.visible:
		_selftest_fail("back to title did not show the title screen")
		return
	# Restart resets everything
	test_override.clear()
	start_race(true)
	if state != State.RACING or player_lap != 1 or player_progress > 0.0 or race_time > 0.1:
		_selftest_fail("restart did not reset the race")
		return
	if engine_player.playing:
		engine_player.stop()
	await get_tree().create_timer(1.2).timeout
	print("SELFTEST OK: start/accelerate/rival/lap/pause/reset/finish/restart all passed")
	print("SELFTEST track_length=%.1f m" % track_length)
	get_tree().quit(0)


func _selftest_fail(message: String) -> void:
	push_error("SELFTEST FAILED: " + message)
	print("SELFTEST FAILED: " + message)
	get_tree().quit(1)


func _take_screenshot(args: PackedStringArray) -> void:
	var path := "user://screenshot.png"
	for arg in args:
		if arg.begins_with("--screenshot-path="):
			path = arg.trim_prefix("--screenshot-path=")
	if "--title" in args:
		title_angle = 2.4
		await get_tree().create_timer(0.5).timeout
	elif "--gantry" in args:
		start_race(true)
		_teleport_player(-28.0, 24.0)
		await get_tree().create_timer(0.35).timeout
	elif "--pause" in args:
		start_race(true)
		_teleport_player(track_length * 0.4, 30.0)
		await get_tree().create_timer(0.4).timeout
		toggle_pause()
		await get_tree().create_timer(0.3).timeout
	else:
		start_race(true)
		_teleport_player(track_length * 1.07, 36.0)
		player_lap = 2
		race_time = 74.5
		lap_time = 31.2
		nitro = 68.0
		for i in rivals.size():
			var r: Dictionary = rivals[i]
			r["progress"] = player_progress + [-42.0, -26.0, 14.0, 30.0, 48.0][i]
			r["speed"] = 34.0
			_update_rival_transform(r, 0.0)
		test_override["gas"] = true
		await get_tree().create_timer(0.7).timeout
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var error := image.save_png(path)
	print("SCREENSHOT saved to %s (error=%d, size=%s)" % [path, error, str(image.get_size())])
	get_tree().quit(0 if error == OK else 1)
