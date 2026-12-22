@tool
class_name GSPickupField
extends Node

## Every [GSPickup] in a level, ticked together.
##
## Collecting them here rather than having each one run its own `_physics_process` is
## not a micro-optimisation: a pickup that ticks itself ticks on whatever schedule the
## engine gives it, and a level with sixty of them then has sixty independent
## timelines that a replay cannot reproduce. One caller, one tick number, one order.
##
## The proximity sweep is the same argument. `Area3D` overlaps arrive on the physics
## server's schedule and are a frame stale after anything moves; comparing simulated
## positions is exact and gives the same answer on a predicting client and an
## authoritative server.

const CHANNEL := "loadout.pickups"

## Someone took something. Carries the pickup so a handler can read what it held.
signal collected(pickup: GSPickup, taker: int, tick: int)

@export_group("Wiring")

## Where the pickups live. Empty collects from this node's own children.
@export var container_ref: GSNodeRef = null

@export_group("Simulation")

## Must match whatever drives [method tick].
@export_range(1, 240, 1) var tick_rate: int = 60

## Whether taking is decided here at all.
##
## Off on a client: the sweep still runs so a HUD can show what is nearby, but nothing
## is taken. A client that took its own pickups would be a client that decides what it
## has.
@export var is_authority: bool = true

## Whether the authority's sweep looks only at pickups near the taker (a per-tick grid of the reach table)
## rather than at every pickup. Same answer and order either way; off is the reference path a parity check
## compares against. One sweep per player per tick over every pickup was the field's whole cost.
@export var sweep_grid: bool = true

## Whether the authority's reach test (which pickups stand within a taker's reach) is answered by GameSpice Sim's
## [code]GSSimPickupReach[/code] when that library is loaded. Same answer and order as the script grid; off, or no
## library, keeps the script. Wired to cvar [code]sv_pickup_native[/code] by the game, default on.
@export var sweep_native: bool = true

## Set by a game whose pickups never move or change reach between [method refresh] calls: the reach table (every
## pickup's transform, radius and height) is then kept across ticks instead of read again on each one.
@export var static_pickups: bool = false

## Whether [method tick] gets the respawns due from [code]GSSimDeadlines[/code] when GameSpice Sim is loaded, rather than
## ask every pickup. Same respawns, same order; safe to change at any time.
@export var tick_native: bool = true:
	set(value):
		if tick_native != value:
			tick_native = value
			_watch_waits()

const _WAITS_CLASS := &"GSSimDeadlines"
## Each pickup's respawn tick under its index in [member _pickups], pushed by the pickup; null: [method tick] walks.
var _waits: Object = null
## [member GSPickup.freed] at the last prune.
var _freed_seen: int = -1

const _REACH_CLASS := &"GSSimPickupReach"
static var _reach_present: int = -1
var _reach_native: Object = null
var _reach_tick: int = -1

var _pickups: Array[GSPickup] = []

## `func(taker: int, pickup: GSPickup) -> bool`. Whether the taker has room.
##
## Left unset every pickup is wanted, which makes [member GSPickup.allow_wasteful_pickup]
## irrelevant — so a game with health packs should wire it.
var wants_fn: Callable = Callable()

## `func(taker: int) -> Array[StringName]`. The taker's tags, for
## [member GSPickup.require_tags]. Left unset, tag requirements are ignored.
var tags_fn: Callable = Callable()

var _collected: int = 0

## The reach table of the authority's sweeps: each pickup's world position, radius and height as read once
## for [member _table_tick], so a tick's sweeps (one per player) do not read every node's transform again.
## Pickups are taken to stand still within a tick; the next tick reads them again.
var _table_tick: int = -1
var _table_pos: PackedVector3Array = PackedVector3Array()
var _table_radius: PackedFloat64Array = PackedFloat64Array()
var _table_height: PackedFloat64Array = PackedFloat64Array()

## The reach table bucketed by horizontal cell ([member _grid_cell] wide, at least the widest radius, so a
## taker's reach never leaves its 3x3 block of cells). Each cell lists table indices in ascending order.
var _grid: Dictionary[Vector2i, PackedInt32Array] = {}
var _grid_cell: float = 1.0
var _grid_tick: int = -1


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	refresh()


## Re-collects the pickups. Call after building a level at runtime.
func refresh() -> void:
	for i in range(_pickups.size()):
		if is_instance_valid(_pickups[i]) and _pickups[i].waits_in(_waits):
			_pickups[i].watch_wait(null, -1)
	_pickups.clear()
	_table_tick = -1
	_freed_seen = GSPickup.freed

	var root: Node = self

	if container_ref != null:
		var resolved := container_ref.resolve_or_null(self, CHANNEL)
		if resolved != null:
			root = resolved

	_collect(root)

	for pickup in _pickups:
		pickup.set_tick_rate(tick_rate)
	_watch_waits()

	GSLog.debug(CHANNEL, "pickups collected", {"count": _pickups.size()})


func _collect(node: Node) -> void:
	for child in node.get_children():
		if child is GSPickup:
			_pickups.append(child)
		_collect(child)


func pickups() -> Array[GSPickup]:
	_prune()
	return _pickups


func available_count() -> int:
	_prune()
	var count := 0
	for pickup in _pickups:
		if pickup.available:
			count += 1
	return count


## Advances every respawn timer.
func tick(current_tick: int) -> int:
	_prune()
	var respawned := 0

	if _waits != null:
		var due: PackedInt64Array = _waits.call(&"due", current_tick)  # perf-lint: allow dynamic_call optional gs-sim class, no static type without the library
		if due.is_empty():
			return 0
		# Declaration order, as the walk below gives. Picked first: a handler of `respawned` may refresh the field.
		due.sort()
		var back: Array[GSPickup] = []  # perf-lint: allow alloc only on a tick something comes back
		for i in due:
			back.append(_pickups[i])
		for pickup in back:
			if is_instance_valid(pickup) and pickup.tick(current_tick):
				respawned += 1
		return respawned

	for pickup in _pickups:
		if pickup.tick(current_tick):
			respawned += 1

	return respawned


## Offers every available pickup within reach of [param position] to [param taker].
##
## Returns what was actually taken. Order is declaration order, which is stable across
## machines — sorting by distance would be nicer and is not worth a per-call sort on
## something that runs once per player per tick.
func sweep(taker: int, position: Vector3, current_tick: int) -> Array[GSPickup]:
	var out: Array[GSPickup] = []
	var use_table := is_authority
	if use_table:
		# Pruned once per tick, with the table: a pickup is only queue_free'd (deferred), so none goes invalid
		# between two sweeps of one tick, and the is_instance_valid walk was the per-player cost of this call.
		_table_for(current_tick)
	else:
		_prune()

	# The authority's grid names the pickups near the taker; otherwise every pickup is a candidate.
	var native := use_table and sweep_native and _reach_twin() != null
	var grid := use_table and (sweep_grid or native)
	var near := PackedInt32Array()
	if native:
		_push_table()
		near = _reach_native.call(&"within", position)  # perf-lint: allow dynamic_call optional gs-sim class, no static type without the library
	elif grid:
		if _grid_tick != _table_tick:
			_build_grid()
		var cx := floori(position.x / _grid_cell)
		var cz := floori(position.z / _grid_cell)
		for dx in range(-1, 2):
			for dz in range(-1, 2):
				var cell: Variant = _grid.get(Vector2i(cx + dx, cz + dz))
				if cell != null:
					near.append_array(cell)
		# Declaration order, as the full walk gives: each cell is ascending, the 3x3 block is not.
		near.sort()

	for k in range(near.size() if grid else _pickups.size()):
		var i := near[k] if grid else k
		var pickup := _pickups[i]
		if not pickup.available:
			continue

		if use_table:
			# GSPickup.in_range, on the values read once this tick.
			var offset := position - _table_pos[i]
			if absf(offset.y) > _table_height[i]:
				continue
			if Vector2(offset.x, offset.z).length() > _table_radius[i]:
				continue
		elif not pickup.in_range(position):
			continue

		if not _tags_allow(taker, pickup):
			continue

		if not is_authority:
			# The client still reports what it is standing on, so a HUD can prompt.
			out.append(pickup)
			continue

		var wanted := true

		if wants_fn.is_valid():
			wanted = bool(wants_fn.call(taker, pickup))

		var res := pickup.take(taker, current_tick, wanted)

		if not res.ok:
			continue

		_collected += 1
		out.append(pickup)
		collected.emit(pickup, taker, current_tick)

	return out


## The indices into [param positions] (a tick's takers, in order) that [method sweep] could give anything: with
## GameSpice Sim one call answers for all of them, and the caller sweeps only those. Without it (or on a client, or
## [member sweep_native] off) every index, so the caller's loop is the same either way. A pickup removed by an
## earlier taker's sweep only makes this a superset; add none between this and those sweeps.
func reachers(positions: PackedVector3Array, current_tick: int) -> PackedInt32Array:
	if is_authority and sweep_native and _reach_twin() != null and _reach_native.has_method(&"reachers"):  # perf-lint: allow dynamic_call one per tick, older gs-sim lacks it
		_table_for(current_tick)
		_push_table()
		return _reach_native.call(&"reachers", positions)  # perf-lint: allow dynamic_call optional gs-sim class, no static type without the library
	var all := PackedInt32Array()
	all.resize(positions.size())
	for i in range(positions.size()):
		all[i] = i
	return all


## Whether [method takers_in] can answer: the authority's field, [member sweep_native] on, and a GameSpice Sim that has it.
func names_takers() -> bool:
	return is_authority and sweep_native and _reach_twin() != null and _reach_native.has_method(&"roster_takers")  # perf-lint: allow dynamic_call one per tick, older gs-sim lacks it


## The ids of the living players of [param state] (a GSSimPlayerState) that [method sweep] could give anything, in its
## roster's order: read off their native rows, so the caller packs no positions. Some may turn out to be out of reach.
## Ask only when [method names_takers]; add no pickup between this and those sweeps.
func takers_in(state: Object, current_tick: int) -> PackedInt64Array:
	_table_for(current_tick)
	_push_table()
	return _reach_native.call(&"roster_takers", state)  # perf-lint: allow dynamic_call optional gs-sim class, no static type without the library


## The reach table for [param current_tick]: read again each tick, or with [member static_pickups] only once
## [method refresh] or a prune has dropped it.
func _table_for(current_tick: int) -> void:
	if _table_tick < 0 or (not static_pickups and _table_tick != current_tick):
		_prune()
		_build_table(current_tick)


func _push_table() -> void:
	if _reach_tick != _table_tick:
		_reach_tick = _table_tick
		_reach_native.call(&"set_table", _table_pos, _table_radius, _table_height)  # perf-lint: allow dynamic_call optional gs-sim class, no static type without the library


func _reach_twin() -> Object:
	if _reach_native != null:
		return _reach_native
	if _reach_present < 0:
		_reach_present = 1 if ClassDB.class_exists(_REACH_CLASS) else 0
	if _reach_present == 1:
		_reach_native = ClassDB.instantiate(_REACH_CLASS)
	return _reach_native


func _build_table(current_tick: int) -> void:
	var n := _pickups.size()
	_table_pos.resize(n)
	_table_radius.resize(n)
	_table_height.resize(n)
	for i in range(n):
		var pickup := _pickups[i]
		_table_pos[i] = pickup.global_position
		_table_radius[i] = pickup.radius
		_table_height[i] = pickup.height
	_table_tick = current_tick
	_reach_tick = -1
	_grid_tick = -1


func _build_grid() -> void:
	_grid.clear()
	var widest := 1.0
	for r in _table_radius:
		widest = maxf(widest, r)
	# A hair wider than the widest reach, so rounding in the divisions cannot put an in-reach pickup two cells away.
	_grid_cell = widest * 1.001 + 0.001
	_grid_tick = _table_tick
	for i in range(_table_pos.size()):
		var key := Vector2i(floori(_table_pos[i].x / _grid_cell), floori(_table_pos[i].z / _grid_cell))
		# Packed arrays are copy-on-write values: append to the local and store it back.
		var cell: PackedInt32Array = _grid.get(key, PackedInt32Array())
		cell.append(i)
		_grid[key] = cell


func _tags_allow(taker: int, pickup: GSPickup) -> bool:
	if pickup.require_tags.is_empty():
		return true

	if not tags_fn.is_valid():
		return true

	var value: Variant = tags_fn.call(taker)

	if typeof(value) != TYPE_ARRAY:
		return true

	for tag in pickup.require_tags:
		if (value as Array).has(tag):
			return true

	return false


## Puts everything back. What a round reset does.
func reset(current_tick: int = 0) -> void:
	_prune()
	for pickup in _pickups:
		pickup.reset(current_tick)


func describe() -> Dictionary:
	_prune()
	return {
		"pickups": _pickups.size(),
		"available": available_count(),
		"collected": _collected,
		"authority": is_authority,
	}


## Hands every pickup's respawn wait to gs-sim, or takes them all back ([member tick_native]).
func _watch_waits() -> void:
	if not tick_native or Engine.is_editor_hint() or not ClassDB.class_exists(_WAITS_CLASS):
		_waits = null
	elif _waits == null:
		_waits = ClassDB.instantiate(_WAITS_CLASS)
	else:
		_waits.call(&"reset")  # perf-lint: allow dynamic_call optional gs-sim class, when the pickups change
	for i in range(_pickups.size()):
		if is_instance_valid(_pickups[i]):
			_pickups[i].watch_wait(_waits, i)


## Drops pickups freed since the last call: the level can free one between refreshes. Nothing to look for until some
## pickup has been freed.
func _prune() -> void:
	if _freed_seen == GSPickup.freed:
		return
	_freed_seen = GSPickup.freed
	var held := _pickups.size()
	for i in range(_pickups.size() - 1, -1, -1):
		if not is_instance_valid(_pickups[i]):
			_pickups.remove_at(i)
			_table_tick = -1
	if _pickups.size() != held:
		_watch_waits()


func describe_lines() -> PackedStringArray:
	_prune()
	var out := PackedStringArray()
	out.append("pickups  %d, %d available" % [_pickups.size(), available_count()])
	for pickup in _pickups:
		out.append("  %-16s %s" % [
			pickup.ammo_pool if pickup.is_ammo() else pickup.item_id,
			"available" if pickup.available else "respawns at %d" % pickup.respawn_tick,
		])
	return out
