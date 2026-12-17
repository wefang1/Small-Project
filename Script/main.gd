extends Node2D

var Room = preload("res://Scene/room.tscn")
var Player = preload("res://Scene/player.tscn")
var font = ThemeDB.fallback_font
var Enemy = preload("res://Scene/Main Enemy.tscn")


@onready var enemies : Node2D = $Enemies

@onready var map: TileMapLayer = $TileMap

@export var tile_size = 32
@export var num_rooms = 15
@export var min_size = 4
@export var max_size = 10
@export var hspread = 100
@export var cull = 0.5

@export var min_enemies = 2
@export var max_enemies = 4
@export var tiles_per_enemy = 25

# Minimum number of map cells between room floors, before corridors are cut.
@export_range(1, 16, 1) var room_gap: int = 4

# Atlas coordinates count from zero and include any empty corner cells.
@export_group("End Portal")
@export var portal_source_id: int = 0
@export var portal_atlas_top_left := Vector2i(39, 24)
@export var portal_size := Vector2i(4, 4)

var portal_layer: TileMapLayer
var player_center: Node2D

@export_group("Player Knockback")
@export_range(0.5, 20.0, 0.5) var radius_tiles := 5.0
@export_range(0.5, 12.0, 0.5) var push_tiles := 3.0
@export_range(0.05, 1.0, 0.01) var push_duration := 0.22
@export_range(0.1, 10.0, 0.1) var knockback_cooldown := 1.0

signal knockback_cast(origin: Vector2, radius: float, distance: float, duration: float)
var knockback_requested := false
var cooldown_left := 0.0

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
var prompt := Label.new()


func _ready() -> void:
	randomize()
	if (map.tile_set == null or map.tile_set.get_terrain_sets_count() == 0
			or map.tile_set.get_terrains_count(0) == 0):
		push_error("Assign the dungeon TileSet to $TileMap and configure floor terrain 0 in set 0.")
		set_process_input(false)
		return

	# Draw after the room floor, before the player. Both layers use the same art.
	portal_layer = TileMapLayer.new()
	portal_layer.name = "EndPortal"
	portal_layer.tile_set = map.tile_set
	portal_layer.collision_enabled = false
	portal_layer.navigation_enabled = false
	portal_layer.occlusion_enabled = false
	map.add_child(portal_layer)

	# Generation status
	var hud := CanvasLayer.new()
	hud.layer = 20
	add_child(hud)
	hud.add_child(prompt)
	prompt.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prompt.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	prompt.offset_top = 32
	prompt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	prompt.add_theme_font_size_override("font_size", 24)
	prompt.add_theme_constant_override("outline_size", 8)
	prompt.add_theme_color_override("font_outline_color", Color.BLACK)
	prompt.text = "Generating dungeon..."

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
	if start_room == null:
		prompt.text = "No starting room. Use the generate map action to retry."
		return

	for room in $Rooms.get_children():
		room.get_node("CollisionShape2D").set_deferred("disabled", true)

	player = Player.instantiate()
	player.position = to_local(start_room.global_position)
	add_child(player)
	# The player's collision shape may be offset from its origin.
	player_center = player.get_node_or_null("CollisionShape2D") as Node2D
	if player_center == null:
		player_center = player

	make_map()
	place_portal()
	spawn_enemies()
	var camera := get_viewport().get_camera_2d()
	if camera:
		camera.reset_smoothing()
		camera.force_update_scroll()

	play_mode = true
	prompt.text = "WASD to move    Q to knock enemies back"
	var current_player = player
	await get_tree().create_timer(2.0).timeout
	'if play_mode and is_instance_valid(current_player) and current_player == player:
		prompt.hide()'


# A timer alone cannot guarantee separation. Search outwards from the position
# picked by the physics simulation until the whole room fits with its margin.
func reserve_room(room) -> Rect2i:
	var bounds: Rect2 = get_room_rect(room, map)
	var step := Vector2(map.tile_set.tile_size)
	var size_cells := Vector2i((bounds.size / step).round()).max(Vector2i(3, 3)).max(portal_size)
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

	if end_room and not play_mode:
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


func place_portal() -> void:
	portal_layer.clear()
	if end_room == null or end_room == start_room:
		push_warning("The portal needs a separate end room.")
		return
	if portal_size.x < 1 or portal_size.y < 1:
		push_warning("Portal Size must be at least 1 by 1.")
		return

	var atlas: TileSetAtlasSource
	if map.tile_set.has_source(portal_source_id):
		atlas = map.tile_set.get_source(portal_source_id) as TileSetAtlasSource
	if atlas == null:
		push_warning("Set Portal Source ID to the atlas containing the portal.")
		return

	# Center the whole graphic, including an even-sized portal in an odd-sized room.
	var first := portal_layer.map_to_local(Vector2i.ZERO)
	var last := portal_layer.map_to_local(portal_size - Vector2i.ONE)
	var center := map.to_local(end_room.global_position)
	portal_layer.position = center - (first + last) * 0.5

	for y in range(portal_size.y):
		for x in range(portal_size.x):
			var cell := Vector2i(x, y)
			var coords := portal_atlas_top_left + cell
			# Never replace a floor tile. Undrawn cells also stay inactive.
			if atlas.has_tile(coords):
				portal_layer.set_cell(cell, portal_source_id, coords)

	if portal_layer.get_used_cells().is_empty():
		push_warning("Check Portal Atlas Top Left and Portal Size. No portal tiles found.")


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_Q:
		if play_mode and not generating and cooldown_left <= 0.0:
			knockback_requested = true


func _physics_process(delta: float) -> void:
	if generating or not play_mode or not is_instance_valid(player_center):
		return
	var local_pos := portal_layer.to_local(player_center.global_position)
	var cell := portal_layer.local_to_map(local_pos)
	if portal_layer.get_cell_source_id(cell) != -1:
		regenerate_dungeon()
		return

	cooldown_left = maxf(0.0, cooldown_left - delta)
	if knockback_requested:
		knockback_requested = false
		cast_knockback()


func cast_knockback() -> void:
	# Work in the same coordinates as the room floors, including a shifted TileMap.
	var origin := map.to_local(player_center.global_position)
	var tile_width := float(map.tile_set.tile_size.x)
	var radius := radius_tiles * tile_width
	cooldown_left = maxf(knockback_cooldown, push_duration)
	knockback_cast.emit(origin, radius, push_tiles * tile_width, push_duration)

	# A short visual pulse stays at the cast position as the player moves.
	var ring := Line2D.new()
	ring.width = 2.0
	ring.closed = true
	ring.default_color = Color(0.48, 0.94, 1.0)
	ring.z_index = 10
	for i in 64:
		ring.add_point(Vector2.RIGHT.rotated(TAU * i / 64.0) * radius)
	add_child(ring)
	ring.global_transform = map.global_transform * Transform2D(0.0, origin)
	var full_scale := ring.scale
	ring.scale *= 0.1
	var pulse := ring.create_tween().set_parallel()
	pulse.tween_property(ring, "scale", full_scale, push_duration).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	pulse.tween_property(ring, "modulate:a", 0.0, push_duration)
	pulse.chain().tween_callback(ring.queue_free)


func _input(event):
	if InputMap.has_action("generate map") and event.is_action_pressed("generate map"):
		regenerate_dungeon()


func regenerate_dungeon() -> void:
	# Lock immediately so the portal and manual input cannot start two resets.
	if generating:
		return
	generating = true
	play_mode = false
	knockback_requested = false
	cooldown_left = 0.0
	prompt.text = "Generating dungeon..."
	prompt.show()
	portal_layer.clear()

	for enemy in enemies.get_children():
		enemy.queue_free()
	if is_instance_valid(player):
		player.queue_free()

	player_center = null
	player = null
	start_room = null
	end_room = null
	path = null
	map.clear()
	for room in $Rooms.get_children():
		room.queue_free()

	await get_tree().process_frame
	make_rooms()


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
		# Extend each side by half the visible area plus two extra tiles.
		var padding := Vector2i((get_camera_size() * 0.5 / Vector2(map.tile_set.tile_size)).ceil())
		bounds = bounds.grow(2)
		for x in range(bounds.position.x - padding.x, bounds.end.x + padding.x):
			for y in range(bounds.position.y - padding.y, bounds.end.y + padding.y):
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

func spawn_enemies():

	var start_cell = map.local_to_map(
		map.to_local(start_room.global_position)
	)

	var end_cell = map.local_to_map(
		map.to_local(end_room.global_position)
	)

	for box in room_rects:

		# Skip the starting and ending rooms
		if box.has_point(start_cell) or box.has_point(end_cell):
			continue

		# Calculate enemy count
		var area = box.size.x * box.size.y

		var enemy_count = clampi(
			ceili(float(area) / maxi(1, tiles_per_enemy)),
			min_enemies,
			max_enemies
		)

		# Collect available floor cells
		var available_cells: Array[Vector2i] = []

		for x in range(box.position.x, box.end.x):
			for y in range(box.position.y, box.end.y):
				available_cells.append(Vector2i(x, y))

		# Randomize enemy positions
		available_cells.shuffle()

		enemy_count = mini(
			enemy_count,
			available_cells.size()
		)

		for i in range(enemy_count):

			var cell = available_cells[i]
			var enemy = Enemy.instantiate()

			var spawn_position = map.to_global(
				map.map_to_local(cell)
			)

			enemy.position = enemies.to_local(
				spawn_position
			)

			# Keep the room-aware enemy's own chase and damage logic.
			var has_chase := "room_box" in enemy and "dungeon_map" in enemy and "player" in enemy
			if has_chase:
				enemy.room_box = box
				enemy.dungeon_map = map
				enemy.player = player
			enemies.add_child(enemy)
			var motion := RoomMotion.new()
			enemy.add_child(motion)
			motion.setup(enemy, map, box, player_center, has_chase)
			knockback_cast.connect(motion.on_knockback)


# Each enemy owns its movement limits. Deleting the enemy also removes its listener.
class RoomMotion extends Node:
	var body: CharacterBody2D
	var tile_map: TileMapLayer
	var target: Node2D
	var collider: CollisionShape2D
	var floor_rect: Rect2
	var fallback_chase: bool
	var resume_physics := false
	var push := Vector2.ZERO
	var remaining := 0.0
	var duration := 0.0

	func setup(enemy: CharacterBody2D, layer: TileMapLayer, box: Rect2i,
			center: Node2D, has_chase: bool) -> void:
		body = enemy
		tile_map = layer
		target = center
		collider = body.get_node_or_null("CollisionShape2D") as CollisionShape2D
		# Apply the limit after normal enemy movement, even at open doorways.
		process_physics_priority = body.process_physics_priority + 1
		var step := Vector2(layer.tile_set.tile_size)
		floor_rect = Rect2(layer.map_to_local(box.position) - step * 0.5, Vector2(box.size) * step)
		fallback_chase = not has_chase
		if fallback_chase:
			# Older enemy scenes have the default platformer controller.
			body.set_physics_process(false)
			body.motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
		keep_inside()

	func body_rect() -> Rect2:
		# Include the collision shape's offset and size, not just the enemy origin.
		if is_instance_valid(collider) and collider.shape != null:
			var relative := tile_map.global_transform.affine_inverse() * collider.global_transform
			return relative * collider.shape.get_rect()
		var half := Vector2(tile_map.tile_set.tile_size) * 0.5
		return Rect2(tile_map.to_local(body.global_position) - half, half * 2.0)

	# Clamp the proposed displacement before moving, so even a large physics
	# step cannot carry the enemy through a doorway. Zero checks normal pursuit.
	func limited_step(step: Vector2) -> Vector2:
		var bounds := body_rect()
		var limit := (floor_rect.size - bounds.size).max(Vector2.ZERO) * 0.5
		var offset := bounds.get_center() - floor_rect.get_center()
		return (offset + step).clamp(-limit, limit) - offset

	func keep_inside() -> void:
		var correction := limited_step(Vector2.ZERO)
		if not correction.is_zero_approx():
			body.global_position += tile_map.global_transform.basis_xform(correction)

	func on_knockback(origin: Vector2, radius: float, distance: float, seconds: float) -> void:
		# A player standing in a doorway can still repel nearby enemies.
		if body.is_queued_for_deletion():
			return
		var away := body_rect().get_center() - origin
		if away.length_squared() > radius * radius:
			return
		if away.is_zero_approx():
			away = floor_rect.get_center() - origin
			if away.is_zero_approx():
				away = Vector2.RIGHT
		if remaining <= 0.0:
			resume_physics = body.is_physics_processing()
		body.set_physics_process(false)
		body.velocity = Vector2.ZERO
		push = away.normalized() * distance
		duration = seconds
		remaining = seconds

	func _physics_process(delta: float) -> void:
		if body.is_queued_for_deletion():
			return
		if remaining > 0.0:
			# Ease out. The steps add up to the requested distance at any tick rate.
			var before := remaining / duration
			remaining = maxf(0.0, remaining - delta)
			var after := remaining / duration
			var step := push * (before * before - after * after)
			body.move_and_collide(tile_map.global_transform.basis_xform(limited_step(step)))
			if remaining <= 0.0 and resume_physics:
				body.set_physics_process(true)
		elif fallback_chase and is_instance_valid(target):
			body.velocity = Vector2.ZERO
			if floor_rect.has_point(tile_map.to_local(target.global_position)):
				body.velocity = body.global_position.direction_to(target.global_position) * 100.0
				body.move_and_slide()
		keep_inside()


# Visible world size in pixels for a centered, unrotated camera.
func get_camera_size() -> Vector2:
	var camera := player.get_node_or_null("Camera2D") as Camera2D
	if camera == null:
		camera = get_viewport().get_camera_2d()
	if camera == null:
		push_warning("No Camera2D found. Using the viewport size at 1x zoom.")
		return get_viewport_rect().size
	return get_viewport_rect().size / camera.zoom
