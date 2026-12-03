extends RefCounted

class_name InkMaker

## NPC job for making ink (recipe: Item.CRAFTING_RECIPES[INK]).

const _Craft = preload("res://scripts/jobs/CraftingHelper.gd")

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	if not _Craft.craft(pawn, Item.Type.INK):
		return false
	_Craft.record(pawn, job, "ink_made")
	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.INK_MAKING)

func required_tool() -> int:
	return Item.Type.FLINT_KNIFE
