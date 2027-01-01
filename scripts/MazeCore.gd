class_name MazeCore
extends RefCounted
## GDScript port of c_src/maze_core.c for builds that cannot start another
## program (the web build). Same seed, same maze: rand() below is glibc's
## generator, so the output matches the C program on Linux exactly.
## Keep the two in step: change one, change the other.

const BASE_W := 21
const BASE_H := 15
const EXPANSION_OFFSET := 2
const FLOOR := 0
const WALL := 1
const MAX_OBJECTS := 24
const DIRS: Array[Vector2i] = [Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, 0), Vector2i(-1, 0)]
const WALL_TEXTS: Array[String] = [
	"牆記得你走過的路。",
	"看得更遠，不代表更接近出口。",
	"太容易看見的門，正在看你。",
	"有些獎賞，可以留在原地。",
]

var _w := BASE_W
var _h := BASE_H
var _grid: Array = []
var _objects: Array = []
var _occupied: Dictionary = {}
var _rand_state: PackedInt64Array = []

# ── The three commands of maze_core ─────────────────────────────

static func generate(seed_value: int) -> Dictionary:
	var core := MazeCore.new()
	core._init_base_maze(seed_value)
	return core._state(seed_value, 0, false, Vector2i(1, 1))

static func expand(seed_value: int, player: Vector2i) -> Dictionary:
	var core := MazeCore.new()
	core._init_base_maze(seed_value)
	core._expand()
	return core._state(seed_value, 1, true, player + Vector2i.ONE * EXPANSION_OFFSET)

static func stats(vision: int, chests: int, puzzles: int, enemies: int, explored: int,
		previous_instability: int, bonus: int) -> Dictionary:
	var instability := _instability(vision, chests, puzzles, enemies, explored, bonus)
	return {
		"version": 2,
		"stats": {
			"vision": vision, "chests": chests, "puzzles": puzzles, "enemies": enemies,
			"explored": explored, "bonus": bonus, "instability": instability,
		},
		"events": _events(instability, previous_instability < 70 and instability >= 70),
	}

# ── Rules ───────────────────────────────────────────────────────

static func _instability(vision: int, chests: int, puzzles: int, enemies: int, explored: int,
		bonus: int) -> int:
	@warning_ignore("integer_division")
	return clampi(vision * 10 + chests * 5 + puzzles * 8 + enemies * 3 + explored / 10 + bonus, 0, 100)

static func _events(instability: int, triggered: bool) -> Dictionary:
	var stage := 0
	if instability >= 81:
		stage = 3
	elif instability >= 61:
		stage = 2
	elif instability >= 31:
		stage = 1
	return {
		"instability_stage": stage,
		"critical_state": instability >= 70,
		"critical_event_triggered": triggered,
	}

# ── glibc srand() / rand() ──────────────────────────────────────

func _srand(seed_value: int) -> void:
	var s := seed_value & 0xFFFFFFFF
	if s == 0:
		s = 1
	if s >= 0x80000000:
		s -= 0x100000000
	var r := PackedInt64Array()
	r.resize(34)
	r[0] = s
	for i in range(1, 31):
		r[i] = (16807 * r[i - 1]) % 2147483647
		if r[i] < 0:
			r[i] += 2147483647
	for i in range(31, 34):
		r[i] = r[i - 31]
	_rand_state = r.slice(3, 34)
	for i in 310:
		_rand()

func _rand() -> int:
	var v := (_rand_state[0] + _rand_state[28]) & 0xFFFFFFFF
	_rand_state.remove_at(0)
	_rand_state.append(v)
	return v >> 1

# ── Maze ────────────────────────────────────────────────────────

func _shuffled_dirs() -> Array[int]:
	var order: Array[int] = [0, 1, 2, 3]
	for i in range(3, 0, -1):
		var j := _rand() % (i + 1)
		var tmp := order[i]
		order[i] = order[j]
		order[j] = tmp
	return order

func _wall_grid(w: int, h: int) -> Array:
	var g: Array = []
	for y in h:
		var row: Array = []
		row.resize(w)
		row.fill(WALL)
		g.append(row)
	return g

@warning_ignore("integer_division")
func _carve(c: Vector2i) -> void:
	var order := _shuffled_dirs()
	var at := c * 2 + Vector2i.ONE
	_grid[at.y][at.x] = FLOOR
	for d in order:
		var nc: Vector2i = c + DIRS[d]
		if nc.x < 0 or nc.x >= (_w - 1) / 2 or nc.y < 0 or nc.y >= (_h - 1) / 2:
			continue
		var n := nc * 2 + Vector2i.ONE
		if _grid[n.y][n.x] == FLOOR:
			continue
		_grid[(at.y + n.y) / 2][(at.x + n.x) / 2] = FLOOR
		_carve(nc)

func _init_base_maze(seed_value: int) -> void:
	_srand(seed_value)
	_w = BASE_W
	_h = BASE_H
	_grid = _wall_grid(_w, _h)
	_carve(Vector2i.ZERO)
	_place_objects()

func _expand() -> void:
	var o := EXPANSION_OFFSET
	var old_w := _w
	var old_h := _h
	var w := old_w + o * 2
	var h := old_h + o * 2
	var g := _wall_grid(w, h)
	for y in old_h:
		for x in old_w:
			g[y + o][x + o] = _grid[y][x]
	for x in range(1, w - 1):
		g[1][x] = FLOOR
		g[h - 2][x] = FLOOR
	for y in range(1, h - 1):
		g[y][1] = FLOOR
		g[y][w - 2] = FLOOR
	for y in range(1, o + 2):
		g[y][o + 1] = FLOOR
	for x in range(o + old_w - 2, w - 1):
		g[o + old_h - 2][x] = FLOOR
	for obj in _objects:
		obj["x"] += o
		obj["y"] += o
	_w = w
	_h = h
	_grid = g

# ── Objects ─────────────────────────────────────────────────────

func _in_bounds(c: Vector2i) -> bool:
	return c.x >= 0 and c.y >= 0 and c.x < _w and c.y < _h

func _can_place(c: Vector2i) -> bool:
	return _in_bounds(c) and _grid[c.y][c.x] == FLOOR and not _occupied.has(c) \
		and c != Vector2i(1, 1)

func _add(obj: Dictionary, c: Vector2i) -> bool:
	if not _can_place(c) or _objects.size() >= MAX_OBJECTS:
		return false
	obj["x"] = c.x
	obj["y"] = c.y
	_objects.append(obj)
	_occupied[c] = true
	return true

func _add_wall_text(text: String, c: Vector2i) -> bool:
	if not _can_place(c):
		return false
	for d in DIRS:
		var n: Vector2i = c + d
		if _in_bounds(n) and _grid[n.y][n.x] == WALL:
			return _add({"type": "wall_text", "text": text}, c)
	return false

func _add_enemy(c: Vector2i) -> bool:
	if not _can_place(c) or _objects.size() >= MAX_OBJECTS:
		return false
	for d in _shuffled_dirs():
		var n: Vector2i = c + DIRS[d]
		if _in_bounds(n) and _grid[n.y][n.x] == FLOOR:
			return _add({"type": "enemy", "patrol": [[c.x, c.y], [n.x, n.y]]}, c)
	return false

## Up to 200 random cells, until `place` accepts one
func _try_random(place: Callable) -> void:
	for i in 200:
		var x := _rand() % _w
		var y := _rand() % _h
		if place.call(Vector2i(x, y)):
			return

@warning_ignore("integer_division")
func _center_floor() -> Vector2i:
	var c := Vector2i(_w / 2, _h / 2)
	if _can_place(c):
		return c
	for r in range(1, maxi(_w, _h)):
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if absi(dx) != r and absi(dy) != r:
					continue
				if _can_place(c + Vector2i(dx, dy)):
					return c + Vector2i(dx, dy)
	return Vector2i(-1, -1)

func _place_objects() -> void:
	_objects = []
	_occupied = {Vector2i(1, 1): true}
	var fake := _center_floor()
	if fake.x >= 0:
		_add({"type": "exit", "exit_type": "false"}, fake)
	else:
		_try_random(func(c): return _add({"type": "exit", "exit_type": "false"}, c))
	# The C version first looks for a floor cell on the outer border. The border of the
	# base maze is always wall, so it always falls back to a random cell.
	_try_random(func(c): return _add({"type": "exit", "exit_type": "true"}, c))
	for type in ["chest", "chest", "key", "vision_core", "vision_core", "vision_core"]:
		_try_random(func(c): return _add({"type": type}, c))
	for text in WALL_TEXTS:
		_try_random(func(c): return _add_wall_text(text, c))
	for i in 2:
		_try_random(_add_enemy)

func _state(seed_value: int, level: int, expanded: bool, player: Vector2i) -> Dictionary:
	var instability := _instability(1, 0, 0, 0, 0, 0)
	return {
		"version": 2,
		"width": _w,
		"height": _h,
		"seed": seed_value,
		"expansion_level": level,
		"expanded_this_frame": expanded,
		"player": {"x": player.x, "y": player.y},
		"tiles": _grid,
		"objects": _objects,
		"stats": {
			"vision": 1, "chests": 0, "puzzles": 0, "enemies": 0, "explored": 0,
			"instability": instability,
		},
		"events": _events(instability, false),
	}
