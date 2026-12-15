extends Node2D

var Room = preload("res://Scene/room.tscn")
var Player = preload("res://Scene/player.tscn")
var font = ThemeDB.fallback_font
var Enemy = preload("res://Scene/Main Enemy.tscn")

@onready var map: TileMapLayer = $TileMap

@export var tile_size = 32
@export var num_rooms = 15
@export var min_size = 4
@export var max_size = 10
@export var hspread = 100
@export var cull = 0.5

# Minimum number of map cells between room floors, before corridors are cut.
@export_range(1, 16, 1) var room_gap: int = 4

const DIRECTIONS = [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
# From the floor to the wall, then from that wall back toward the floor.
const FACING_FLOOR = {
	Vector2i.LEFT: TileSet.CELL_NEIGHBOR_RIGHT_SIDE,
	Vector2i.RIGHT: TileSet.CELL_NEIGHBOR_LEFT_SIDE,
	Vector2i.UP: TileSet.CELL_NEIGHBOR_BOTTOM_SIDE,
	Vector2i.DOWN: TileSet.CELL_NEIGHBOR_TOP_SIDE,
}

var room_rects: Array[Rect2i] = []

var path: AStar2D
var generating = false

var start_room = null
var end_room = null
var play_mode = false
var player = null


func _ready() -> void:
	randomize()
	if (map.tile_set == null or map.tile_set.get_terrain_sets_count() == 0
			or map.tile_set.get_terrains_count(0) == 0):
		push_error("Assign the dungeon TileSet to $TileMap and configure floor terrain 0 in set 0.")
		set_process_input(false)
		return
	make_rooms()

func make_rooms():
	generating = true
	room_rects.clear()

	for i in range(num_rooms):
		var pos = Vector2(randf_range(-hspread, hspread), 0)
		var r = Room.instantiate()

		var w = randi_range(min_size, max_size)
		var h = randi_range(min_size, max_size)

		r.make_room(pos, Vector2(w, h) * tile_size)
		$Rooms.add_child(r)

	# Wait for movement to stop
	await get_tree().create_timer(1.1).timeout

	# Cull rooms
	var room_positions = []
	var rooms = $Rooms.get_children()
	var remaining = rooms.size()
	# Keep at least two rooms if there are two or more to start with.
	for room in rooms:
		if randf() < cull and remaining > 2:
			room.queue_free()
			remaining -= 1
		else:
			room.freeze = true
			var box := reserve_room(room)
			room_rects.append(box)
			# Move the temporary room to its grid position before building the MST.
			var first := map.map_to_local(box.position)
			var last := map.map_to_local(box.end - Vector2i.ONE)
			room.global_position = map.to_global((first + last) * 0.5)
			room_positions.append(room.global_position)

	await get_tree().process_frame

	# Generate minimum spanning tree
	path = find_mst(room_positions)

	# Find start and end rooms
	find_start_end_rooms()

	generating = false


# A timer alone cannot guarantee separation. Search outwards from the position
# picked by the physics simulation until the whole room fits with its margin.
func reserve_room(room) -> Rect2i:
	var bounds: Rect2 = get_room_rect(room, map)
	var step := Vector2(map.tile_set.tile_size)
	var size_cells := Vector2i((bounds.size / step).round()).max(Vector2i(3, 3))
	var origin := map.local_to_map(bounds.position + step * 0.5)
	var pending: Array[Vector2i] = [origin]
	var seen := {origin: true}
	var index := 0
	while index < pending.size():
		var candidate := Rect2i(pending[index], size_cells)
		var fits := true
		for placed in room_rects:
			if placed.grow(room_gap).intersects(candidate):
				fits = false
				break
		if fits:
			return candidate
		for direction in DIRECTIONS:
			var next: Vector2i = pending[index] + direction
			if not seen.has(next):
				seen[next] = true
				pending.append(next)
		index += 1
	return Rect2i()  # An unbounded square grid always has a free position.


func _draw():
	if start_room:
		draw_string(
			font,
			to_local(start_room.global_position) - Vector2(125, 0),
			"start",
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			32,
			Color.AQUA
		)

	if end_room:
		draw_string(
			font,
			to_local(end_room.global_position) - Vector2(125, 0),
			"end",
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			32,
			Color.RED
		)

	if play_mode:
		return

	for room in $Rooms.get_children():
		draw_rect(
			get_room_rect(room, self),
			Color.GREEN,
			false
		)

	if path:
		for p in path.get_point_ids():
			for c in path.get_point_connections(p):

				# Avoid drawing the same connection twice
				if c > p:
					var pp = to_local(path.get_point_position(p))
					var cp = to_local(path.get_point_position(c))

					draw_line(pp, cp, Color.YELLOW, 15, true)


func _process(_delta: float) -> void:
	queue_redraw()


func _input(event):
	if event.is_action_pressed("space") and not generating:
		generating = true

		if is_instance_valid(player):
			player.queue_free()

		player = null
		play_mode = false
		start_room = null
		end_room = null
		path = null

		map.clear()

		for n in $Rooms.get_children():
			n.queue_free()

		await get_tree().process_frame
		make_rooms()

	if not generating and not play_mode:

		if start_room == null:
			return

		make_map()

		# Disable temporary room collisions
		for room in $Rooms.get_children():
			room.get_node("CollisionShape2D").set_deferred("disabled", true)

		# Generate player
		player = Player.instantiate()
		player.position = to_local(start_room.global_position)
		add_child(player)

		play_mode = true


func find_mst(nodes):
	# Prim's algorithm
	var mst = AStar2D.new()

	if nodes.is_empty():
		return mst

	mst.add_point(mst.get_available_point_id(), nodes.pop_front())

	while not nodes.is_empty():
		var min_dist = INF
		var min_p = null
		var p_id = -1

		for p1 in mst.get_point_ids():
			var p = mst.get_point_position(p1)

			for p2 in nodes:
				if p.distance_to(p2) < min_dist:
					min_dist = p.distance_to(p2)
					min_p = p2
					p_id = p1

		var n = mst.get_available_point_id()

		mst.add_point(n, min_p)
		mst.connect_points(p_id, n)

		nodes.erase(min_p)

	return mst


func find_start_end_rooms():
	var rooms = $Rooms.get_children()

	if rooms.is_empty():
		return

	start_room = rooms[0]
	end_room = rooms[0]

	# Order by x, breaking ties with y for vertically aligned rooms.
	for room in rooms:
		if room.global_position < start_room.global_position:
			start_room = room

		if room.global_position > end_room.global_position:
			end_room = room


func get_room_rect(room, target):
	# room.size represents half of the room dimensions
	var half_size = room.size

	var ul = target.to_local(
		room.to_global(-half_size)
	)

	var br = target.to_local(
		room.to_global(half_size)
	)

	return Rect2(ul, br - ul).abs()


func make_map():
	if generating or path == null or room_rects.is_empty():
		return
	map.clear()

	# Use one dictionary for every walkable cell. Its value tells us which
	# texture to use later. A corridor that crosses a room keeps the room floor.
	var floor_cells := {}
	var bounds := room_rects[0]
	for box in room_rects:
		bounds = bounds.merge(box)
		for x in range(box.position.x, box.end.x):
			for y in range(box.position.y, box.end.y):
				floor_cells[Vector2i(x, y)] = "room"

	var path_cells: Array[Vector2i] = []
	for p in path.get_point_ids():
		for conn in path.get_point_connections(p):
			if conn > p:
				var start := map.local_to_map(map.to_local(path.get_point_position(p)))
				var end := map.local_to_map(map.to_local(path.get_point_position(conn)))
				carve_path(start, end, path_cells)

	for cell in path_cells:
		if not floor_cells.has(cell):
			floor_cells[cell] = "path"

	# Support both layouts used by this dungeon. The pairs are (set, terrain).
	# Three sets: ROOM (0,0), PATH (1,0), background (2,0).
	# Two sets:   ROOM (0,0), PATH (0,1), background (1,0).
	var sets := map.tile_set.get_terrain_sets_count()
	var bg_set := 2 if sets >= 3 else 1
	var path_id := Vector2i(1, 0) if sets >= 3 else Vector2i(0, 1)
	if sets > bg_set and map.tile_set.get_terrains_count(bg_set) > 0:
		var bg_cells: Array[Vector2i] = []
		bounds = bounds.grow(2)
		for x in range(bounds.position.x, bounds.end.x):
			for y in range(bounds.position.y, bounds.end.y):
				bg_cells.append(Vector2i(x, y))
		map.set_cells_terrain_connect(bg_cells, bg_set, 0, false)

	# Solve the outline once. The wall terrain now sees the doorways as floor.
	var walkable: Array[Vector2i] = []
	walkable.assign(floor_cells.keys())
	map.set_cells_terrain_connect(walkable, 0, 0, false)

	# set_cell changes one cell without recomputing adjacent wall tiles.
	var tiles := find_dungeon_tiles(path_id)
	for cell in walkable:
		var kind: String = floor_cells[cell]
		var data := map.get_cell_tile_data(cell)
		if kind == "path" and tiles.has("path"):
			paint_tile(cell, tiles["path"])
		elif data == null or is_solid(data) or data.terrain != 0 or data.terrain_set != 0:
			if tiles.has("room"):
				paint_tile(cell, tiles["room"])

		# Some corner variants in the TileSet lack collision polygons.
		# Close only the outside of the walkable area, never a doorway.
		if tiles.has("wall"):
			for direction in DIRECTIONS:
				var side: Vector2i = cell + direction
				if not floor_cells.has(side) and not is_solid(map.get_cell_tile_data(side)):
					paint_tile(side, tiles.get(direction, tiles["wall"]))


func is_solid(data: TileData) -> bool:
	if data != null:
		for layer in map.tile_set.get_physics_layers_count():
			if data.get_collision_polygons_count(layer) > 0:
				return true
	return false


# Find existing tiles by terrain and collision, so changing the atlas coordinates
# does not break the generator. A missing path texture falls back to room floor.
func find_dungeon_tiles(path_id: Vector2i) -> Dictionary:
	var tiles := {}
	var ts := map.tile_set
	for i in ts.get_source_count():
		var source_id := ts.get_source_id(i)
		var atlas := ts.get_source(source_id) as TileSetAtlasSource
		if atlas == null:
			continue
		for j in atlas.get_tiles_count():
			var coords := atlas.get_tile_id(j)
			var data := atlas.get_tile_data(coords, 0)
			var terrain_id := Vector2i(data.terrain_set, data.terrain)
			if is_solid(data):
				if data.terrain_set != 0:
					continue
				if not tiles.has("wall"):
					tiles["wall"] = [source_id, coords]
				# Choose a wall that faces its neighboring floor if possible.
				for direction in DIRECTIONS:
					var bit: int = FACING_FLOOR[direction]
					if data.is_valid_terrain_peering_bit(bit) and data.get_terrain_peering_bit(bit) == 0:
						tiles[direction] = [source_id, coords]
			elif terrain_id == Vector2i(0, 0):
				tiles["room"] = [source_id, coords]
			elif terrain_id == path_id:
				tiles["path"] = [source_id, coords]
	if not tiles.has("room"):
		push_warning("Set a walkable floor tile to terrain 0 in terrain set 0.")
	if not tiles.has("wall"):
		push_warning("Check the TileSet. The room border needs solid wall tiles in set 0.")
	return tiles


func paint_tile(cell: Vector2i, tile: Array) -> void:
	map.set_cell(cell, tile[0], tile[1])


func carve_path(a: Vector2i, b: Vector2i, path_cells: Array[Vector2i]):
	# Join the two room centers with a two-cell-wide L. Fill the whole 2x2
	# square at the bend even when going left or up.
	var bend := Vector2i(b.x, a.y) if randf() < 0.5 else Vector2i(a.x, b.y)
	for point in [a, b]:
		var lo := bend.min(point)
		var hi := bend.max(point) + Vector2i.ONE
		for x in range(lo.x, hi.x + 1):
			for y in range(lo.y, hi.y + 1):
				path_cells.append(Vector2i(x, y))
