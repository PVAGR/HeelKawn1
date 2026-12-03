extends RefCounted

class_name ToolMaker

## NPC job for crafting pens (recipe: Item.CRAFTING_RECIPES[PEN]).

const _Craft = preload("res://scripts/jobs/CraftingHelper.gd")

func perform_work(pawn: HeelKawnian, job: Job) -> bool:
	if not _Craft.craft(pawn, Item.Type.PEN):
		return false
	_Craft.record(pawn, job, "pen_crafted")
	job.complete(pawn)
	return true

func get_work_time() -> int:
	return Job.tool_job_work_ticks(Job.Type.TOOL_MAKING)

func required_tool() -> int:
	return Item.Type.FLINT_KNIFE  # carving tool
