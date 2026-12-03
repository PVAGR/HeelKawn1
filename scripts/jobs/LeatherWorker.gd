extends RefCounted

class_name LeatherWorker

## NPC job for tanning leather (recipe: Item.CRAFTING_RECIPES[LEATHER]).

const _Craft = preload("res://scripts/jobs/CraftingHelper.gd")

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	if not _Craft.craft(pawn, Item.Type.LEATHER):
		return false
	_Craft.record(pawn, job, "leather_tanned")
	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.LEATHER_MAKING)

func required_tool() -> int:
	return Item.Type.FLINT_KNIFE  # tanning knife
