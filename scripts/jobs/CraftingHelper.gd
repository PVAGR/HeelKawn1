extends RefCounted

## Shared crafting logic for the NPC crafting jobs (PaperMaker, LeatherWorker,
## InkMaker, ToolMaker, BookBinder).
##
## Recipes come from Item.CRAFTING_RECIPES (single source of truth). Inputs are
## taken from what the pawn is carrying first, then from colony stockpiles.
## The output is deposited into the nearest stockpile that accepts it; if none
## exists it goes into the pawn's hands (only when the hands are free).


## Units of `item_type` the pawn could use right now (carried + stockpiled).
static func available(pawn, item_type: int) -> int:
	var n: int = 0
	if StockpileManager != null:
		n += StockpileManager.total_count_of(item_type)
	if pawn != null and pawn.data != null and pawn.data.carrying == item_type:
		n += int(pawn.data.carrying_qty)
	return n


static func can_craft(pawn, output_type: int) -> bool:
	if pawn == null or pawn.data == null:
		return false
	var recipe: Array = Item.get_recipe(output_type)
	if recipe.is_empty():
		return false
	for entry in recipe:
		var t: int = int(entry.get("type", Item.Type.NONE))
		var q: int = int(entry.get("qty", 0))
		if t == Item.Type.NONE or q <= 0:
			continue
		if available(pawn, t) < q:
			return false
	return true


## Consume the recipe inputs and deposit one `output_type`. Returns false
## (consuming nothing) if the inputs are not all available.
static func craft(pawn, output_type: int) -> bool:
	if not can_craft(pawn, output_type):
		return false
	var d = pawn.data
	for entry in Item.get_recipe(output_type):
		var t: int = int(entry.get("type", Item.Type.NONE))
		var need: int = int(entry.get("qty", 0))
		if t == Item.Type.NONE or need <= 0:
			continue
		if d.carrying == t and d.carrying_qty > 0:
			var from_carry: int = mini(need, int(d.carrying_qty))
			d.carrying_qty -= from_carry
			need -= from_carry
			if d.carrying_qty <= 0:
				d.clear_carry()
		if need > 0 and not StockpileManager.remove_item(t, need):
			push_warning("[CraftingHelper] stockpile short on item %d while crafting %d" % [t, output_type])
			return false
	_deposit(pawn, output_type, 1)
	return true


static func _deposit(pawn, item_type: int, qty: int) -> void:
	var d = pawn.data
	if StockpileManager != null:
		var zone = StockpileManager.find_drop_zone(item_type, d.tile_pos)
		if zone != null:
			zone.add_item(item_type, qty)
			return
	if d.carrying == Item.Type.NONE or d.carrying_qty <= 0:
		d.carrying = item_type
		d.carrying_qty = qty
	elif d.carrying == item_type:
		d.carrying_qty += qty
	else:
		push_warning("[CraftingHelper] no stockpile accepts item %d and hands are full; output lost" % item_type)


static func record(pawn, job, event_type: String) -> void:
	if WorldMemory != null:
		WorldMemory.record_event({
			"type": event_type,
			"pawn_id": int(pawn.data.id),
			"tile": job.tile,
			"tick": GameManager.tick_count if GameManager != null else 0,
		})
