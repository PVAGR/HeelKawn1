extends RefCounted

class_name BookBinder

## NPC job for binding books from paper (leather/ink assumed via stockpile).
## NOTE: Full multi-material recipe (5 paper + 2 leather + 1 ink) requires
## multi-item inventory; for now we gate on the primary material (paper).

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	# Require the pawn to actually be carrying the primary material.
	if pawn.data.carrying != Item.Type.PAPER or pawn.data.carried_count < 5:
		return false

	# Consume 5 paper, produce 1 book
	pawn.data.carried_count -= 5
	var book = BookItem.new("")  # empty content
	StockpileManager.add_item_to_nearest(book, pawn.data.tile_pos)
	WorldMemory.record_event({
		"type": "book_bound",
		"pawn_id": int(pawn.data.id),
		"tile": job.tile,
		"tick": GameManager.tick_count,
	})

	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.BOOK_BINDING)

func required_tool() -> int:
	return Item.Type.PEN  # binding needs precision
