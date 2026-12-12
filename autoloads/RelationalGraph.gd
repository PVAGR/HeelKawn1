extends Node
## RelationalGraph.gd — Core relational ontology for HeelKawn
## Nodes: people, households, settlements, regions, items, beliefs, treaties, etc.
## Edges: kinship, trade, hostility, teaching, migration, loyalty, trauma, memory, etc.
##
## - Deterministic, append-only (for canonical history)
## - Supports querying, adding, and traversing relationships
## - No direct world mutation; only records and queries relations
## - Designed for extension by other systems (AI, memory, authority, etc.)

## Node and edge storage
var nodes := {} # id -> {"type": String, "data": Dictionary}
var edges := [] # [{"from": id, "to": id, "type": String, "data": Dictionary}]
var _next_auto_id: int = 1


## Add a node (returns node id)
func add_node(node_type: String, data: Dictionary = {}) -> Variant:
	var node_id: Variant = data["id"] if data.has("id") else _allocate_auto_id(node_type)
	nodes[node_id] = {"type": node_type, "data": data.duplicate(true)}
	return node_id


## Add an edge between nodes
func add_edge(from_id, to_id, edge_type: String, data: Dictionary = {}) -> void:
	edges.append({"from": from_id, "to": to_id, "type": edge_type, "data": data.duplicate(true)})


## Query all edges of a given type for a node
func get_edges(node_id, edge_type: String = "") -> Array:
	var out: Array = []
	for e in edges:
		if _edge_touches(e, node_id) and (edge_type == "" or str(e.get("type", "")) == edge_type):
			out.append(e)
	return out


## Type-tolerant endpoint match: pawn edges use int ids while household and
## other conceptual nodes use String ids, so comparing across types must be
## false — never a SCRIPT ERROR ('String' == 'int' is invalid in GDScript).
func _edge_touches(e: Dictionary, node_id) -> bool:
	var ef: Variant = e.get("from")
	var et: Variant = e.get("to")
	if typeof(ef) == typeof(node_id) and ef == node_id:
		return true
	return typeof(et) == typeof(node_id) and et == node_id


## Query all nodes of a given type
func get_nodes_by_type(node_type: String) -> Array:
	var out: Array = []
	for id in nodes:
		if nodes[id]["type"] == node_type:
			out.append({"id": id, "data": nodes[id]["data"]})
	return out


## Find all neighbors of a node (optionally by edge type)
func get_neighbors(node_id, edge_type: String = "") -> Array:
	var out: Array = []
	for e in edges:
		if _edge_touches(e, node_id) and (edge_type == "" or str(e.get("type", "")) == edge_type):
			var neighbor = e["to"] if (typeof(e.get("from")) == typeof(node_id) and e["from"] == node_id) else e["from"]
			out.append(neighbor)
	return out


## Deterministic serialization for append-only history
func to_save_dict() -> Dictionary:
	return {
		"nodes": nodes.duplicate(true),
		"edges": edges.duplicate(true),
		"next_auto_id": _next_auto_id,
	}


## Load from saved state
func from_save_dict(d: Dictionary) -> void:
	nodes = d.get("nodes", {}).duplicate(true)
	edges = d.get("edges", []).duplicate(true)
	_next_auto_id = int(d.get("next_auto_id", 1))


## Clear all data (for tests or resets)
func clear() -> void:
	nodes.clear()
	edges.clear()
	_next_auto_id = 1


func _allocate_auto_id(node_type: String) -> String:
	var node_id: String = ""
	while true:
		node_id = "%s:auto:%d" % [node_type, _next_auto_id]
		_next_auto_id += 1
		if not nodes.has(node_id):
			return node_id
	return node_id
