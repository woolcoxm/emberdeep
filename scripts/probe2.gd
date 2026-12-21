extends SceneTree

## Signature probe: what does draw_string actually look like in this Godot build?

func _init() -> void:
	print("--- CanvasItem.draw_string signatures ---")
	for m in ClassDB.class_get_method_list("CanvasItem"):
		if m["name"] == "draw_string":
			var arg_names := []
			for a in m["args"]:
				arg_names.append("%s:%s" % [a["name"], a["type"]])
			print("  draw_string(", ", ".join(arg_names), ")  default_args=", m.get("default_args", []))
	print("--- ThemeDB ---")
	print("  fallback_font: ", ThemeDB.fallback_font)
	quit(0)