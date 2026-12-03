extends RefCounted

class_name ToolMaker

## NPC job for crafting pens from sticks.

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	# Require the pawn to actually be carrying the required materials.
	if pawn.data.carrying != Item.Type.STICK or pawn.data.carried_count < 3:
		return false

	# Consume 3 sticks, produce 1 pen
	pawn.data.carried_count -= 3
	var pen = Item.new()
	pen.type = Item.Type.PEN
	StockpileManager.add_item_to_nearest(pen, pawn.data.tile_pos)
	WorldMemory.record_event({
		"type": "pen_crafted",
		"pawn_id": int(pawn.data.id),
		"tile": job.tile,
		"tick": GameManager.tick_count,
	})

	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.TOOL_MAKING)

func required_tool() -> int:
	return Item.Type.FLINT_KNIFE  # carving tool
