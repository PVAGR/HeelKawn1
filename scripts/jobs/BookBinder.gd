extends RefCounted

class_name BookBinder

## NPC job for binding books (recipe: Item.CRAFTING_RECIPES[BOOK] -- paper,
## leather and ink). Inputs are drawn from carried items and stockpiles, so the
## full multi-material recipe works with the single-slot carry model.

const _Craft = preload("res://scripts/jobs/CraftingHelper.gd")

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	if not _Craft.craft(pawn, Item.Type.BOOK):
		return false
	_Craft.record(pawn, job, "book_bound")
	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.BOOK_BINDING)

func required_tool() -> int:
	return Item.Type.PEN  # binding needs precision
