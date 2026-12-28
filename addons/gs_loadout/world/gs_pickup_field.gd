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

## Set by a game whose pickups never move or change reach between [method refresh] calls: the reach table (every
## pickup's transform, radius and height) is then kept across ticks instead of read again on each one.
@export var static_pickups: bool = false

const _WAITS_CLASS := &"GSSimDeadlines"
## Each pickup's respawn tick under its index in [member _pickups], pushed by the pickup.
var _waits: Object = null
## [member GSPickup.freed] at the last prune.
var _freed_seen: int = -1

const _REACH_CLASS := &"GSSimPickupReach"
## gs-sim's reach table of every pickup, in [member _pickups]' order.
var _reach: Object = null
## Whether the missing library was already reported.
var _asked: bool = false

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

## The tick [member _reach] was last filled for; below zero: fill it on the next ask. Pickups are taken to stand still
## within a tick.
var _table_tick: int = -1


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

	if _waits == null:
		return 0
	var due: PackedInt64Array = _waits.call(&"due", current_tick)  # perf-lint: allow dynamic_call (gs-sim is asked by name; one call a tick)
	if due.is_empty():
		return 0
	# Declaration order. Picked first: a handler of `respawned` may refresh the field.
	due.sort()
	var back: Array[GSPickup] = []  # perf-lint: allow alloc only on a tick something comes back
	for i in due:
		back.append(_pickups[i])
	for pickup in back:
		if is_instance_valid(pickup) and pickup.tick(current_tick):
			respawned += 1
	return respawned


## Offers every available pickup within reach of [param position] to [param taker].
##
## Returns what was actually taken. Order is declaration order, which is stable across
## machines — sorting by distance would be nicer and is not worth a per-call sort on
## something that runs once per player per tick.
func sweep(taker: int, position: Vector3, current_tick: int) -> Array[GSPickup]:
	var out: Array[GSPickup] = []
	if not _table_for(current_tick):
		return out
	for i: int in _reach.call(&"within", position):  # perf-lint: allow dynamic_call (gs-sim is asked by name; only for a taker in reach)
		# A handler of `collected` may have refreshed the field.
		if i >= _pickups.size():
			break
		var pickup := _pickups[i]
		if not is_instance_valid(pickup) or not pickup.available:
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


## The indices into [param positions] (a tick's takers, in order) that [method sweep] could give anything: one call
## answers for all of them, and the caller sweeps only those. A pickup removed by an earlier taker's sweep only makes
## this a superset; add none between this and those sweeps.
func reachers(positions: PackedVector3Array, current_tick: int) -> PackedInt32Array:
	if not _table_for(current_tick):
		return PackedInt32Array()
	return _reach.call(&"reachers", positions)  # perf-lint: allow dynamic_call (gs-sim is asked by name; one call a tick)


## Whether [method takers_in] can answer: the authority's field with gs-sim loaded.
func names_takers() -> bool:
	return is_authority and _reach_ready()


## The ids of the living players of [param state] (a GSSimPlayerState) that [method sweep] could give anything, in its
## roster's order: read off their native rows, so the caller packs no positions. Some may turn out to be out of reach.
## Ask only when [method names_takers]; add no pickup between this and those sweeps.
func takers_in(state: Object, current_tick: int) -> PackedInt64Array:
	if not _table_for(current_tick):
		return PackedInt64Array()
	return _reach.call(&"roster_takers", state)  # perf-lint: allow dynamic_call (gs-sim is asked by name; one call a tick)


## Fills the reach table for [param current_tick]: read again each tick, or with [member static_pickups] only once
## [method refresh] or a prune has dropped it. False without gs-sim.
func _table_for(current_tick: int) -> bool:
	if not _reach_ready():
		return false
	if _table_tick < 0 or (not static_pickups and _table_tick != current_tick):
		_prune()
		_reach.call(&"gather", _pickups)  # perf-lint: allow dynamic_call (gs-sim is asked by name; one call a tick)
		_table_tick = current_tick
	return true


func _reach_ready() -> bool:
	if _reach == null and not _asked:
		_asked = true
		if ClassDB.class_exists(_REACH_CLASS):
			_reach = ClassDB.instantiate(_REACH_CLASS)
		else:
			push_error("GSPickupField needs GameSpice Sim (GSSimPickupReach): nothing can be picked up")
	return _reach != null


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


## Hands every pickup's respawn wait to gs-sim.
func _watch_waits() -> void:
	if Engine.is_editor_hint() or not ClassDB.class_exists(_WAITS_CLASS):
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
