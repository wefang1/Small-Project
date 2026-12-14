extends Node2D

var Room = preload("res://Scene/room.tscn")
var Player = preload("res://Scene/player.tscn")
var font = ThemeDB.fallback_font

@onready var map: TileMapLayer = $TileMap

@export var tile_size = 32
@export var num_rooms = 15
@export var min_size = 4
@export var max_size = 10
@export var hspread = 100
@export var cull = 0.5

var room_gap = 1

var path: AStar2D
var generating = false

var start_room = null
var end_room = null
var play_mode = false
var player = null
 

func _ready() -> void:
	randomize()
	make_rooms()


func make_rooms():
	generating = true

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
	# Check whether the size of the room is too small or not
	for room in rooms:
		if randf() < cull and remaining > 2:
			room.queue_free()
			remaining -= 1
		else:
			room.freeze = true
			room_positions.append(room.global_position)
	
	await get_tree().process_frame
	
	# Generate minimum spanning tree
	path = find_mst(room_positions)
	
	# Find start and end rooms
	find_start_end_rooms()

	generating = false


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
	
		if map.get_used_cells().is_empty():
			make_map()
	
		# Disable temporary room collisions
		for room in $Rooms.get_children():
			room.get_node("CollisionShape2D").set_deferred("disabled", true)
	
		# Generate player
		player = Player.instantiate()
		add_child(player)
	
		player.global_position = start_room.global_position
	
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
	
	# Find the leftmost and rightmost rooms
	for room in rooms:
		if room.global_position.x < start_room.global_position.x:
			start_room = room
	
		if room.global_position.x > end_room.global_position.x:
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
	if generating or path == null:
		return
	
	map.clear()
	
	var bg_cells: Array[Vector2i] = []
	var room_cells: Array[Vector2i] = []
	var path_cells: Array[Vector2i] = []
	
	
	var rooms = $Rooms.get_children()
	
	if rooms.is_empty():
		return
	
	# Calculate the full map boundary
	var full_rect = get_room_rect(rooms[0], map)
	
	for room in rooms:
		var r = get_room_rect(room, map)
		full_rect = full_rect.merge(r)
	
	var topleft = map.local_to_map(full_rect.position)
	var bottomright = map.local_to_map(full_rect.end)
	
	# Add extra space around the dungeon
	topleft -= Vector2i(2, 2)
	bottomright += Vector2i(2, 2)
	
	# Fill the map with wall tiles
	for x in range(topleft.x, bottomright.x + 1):
		for y in range(topleft.y, bottomright.y + 1):
			bg_cells.append(Vector2i(x, y))
	
	# Carve rooms
	for room in rooms:
		var r = get_room_rect(room, map)
		var ul = map.local_to_map(r.position)
		var br = map.local_to_map(r.end)
		
		for x in range(ul.x, br.x + 1):
			for y in range(ul.y, br.y + 1):
				var cell = Vector2i(x, y)
				# Only carve tiles inside the room
				if r.has_point(map.map_to_local(cell)):
					room_cells.append(cell)
	
	# Carve corridors using MST connections
	for p in path.get_point_ids():
		for conn in path.get_point_connections(p):
			
			# Avoid carving the same connection twice
			if conn > p:
				var start = map.local_to_map(
					map.to_local(path.get_point_position(p))
				)
				
				var end = map.local_to_map(
					map.to_local(path.get_point_position(conn))
				)
				
				carve_path(start, end, path_cells)
	
	map.set_cells_terrain_connect(bg_cells, 2, 0, false)
	map.set_cells_terrain_connect(path_cells, 1, 0, false)
	map.set_cells_terrain_connect(room_cells, 0, 0, false)



func carve_path(pos1, pos2, path_cells: Array[Vector2i]):
	# Randomly choose the direction of the corridor
	var x_y = pos1
	var y_x = pos2
	
	if randi() % 2 > 0:
		x_y = pos2
		y_x = pos1
	
	# Carve horizontal corridor
	for x in range(mini(pos1.x, pos2.x), maxi(pos1.x, pos2.x) + 1):
		path_cells.append(Vector2i(x, x_y.y))
		path_cells.append(Vector2i(x, x_y.y + 1))
	
	# Carve vertical corridor
	for y in range(mini(pos1.y, pos2.y), maxi(pos1.y, pos2.y) + 1):
		path_cells.append(Vector2i(y_x.x, y))
		path_cells.append(Vector2i(y_x.x + 1, y))
