extends RefCounted

class_name PaperMaker

## NPC job for making paper (recipe: Item.CRAFTING_RECIPES[PAPER]).

const _Craft = preload("res://scripts/jobs/CraftingHelper.gd")

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	if not _Craft.craft(pawn, Item.Type.PAPER):
		return false
	_Craft.record(pawn, job, "paper_made")
	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.PAPER_MAKING)

func required_tool() -> int:
	return Item.Type.FLINT_KNIFE  # cutting tool
