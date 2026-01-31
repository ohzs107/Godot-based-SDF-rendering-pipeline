@tool
extends EditorPlugin

var overlay_control
var preview_viewport

func _enter_tree():
    overlay_control = PanelContainer.new()
    overlay_control.name = "CustomizedPipelinePreview"
    overlay_control.mouse_filter = Control.MOUSE_FILTER_IGNORE

    # Anchor to bottom-right corner (anchor all sides to 1.0 and position via offsets)
    overlay_control.anchor_left = 1.0
    overlay_control.anchor_top = 1.0
    overlay_control.anchor_right = 1.0
    overlay_control.anchor_bottom = 1.0
    # Set offsets to place a 256x192 panel with 10px margin from bottom-right
    overlay_control.offset_left = -266
    overlay_control.offset_top = -202
    overlay_control.offset_right = -10
    overlay_control.offset_bottom = -10
    overlay_control.custom_minimum_size = Vector2(256, 192)
    overlay_control.visible = true

    # Add a semi-transparent background to make the panel visible in the editor
    var style = StyleBoxFlat.new()
    style.bg_color = Color(0, 0, 0, 0.5)
    style.border_width_top = 1
    style.border_width_left = 1
    style.border_width_right = 1
    style.border_width_bottom = 1
    style.border_color = Color(0.2, 0.2, 0.2, 0.8)
    overlay_control.add_theme_stylebox_override("panel", style)

    var label = Label.new()
    label.text = "Pipeline Preview"
    overlay_control.add_child(label)

    var base_control = get_editor_interface().get_base_control()
    if base_control:
        base_control.add_child(overlay_control)

func _exit_tree():
    if overlay_control and overlay_control.get_parent():
        overlay_control.get_parent().remove_child(overlay_control)
        overlay_control.free()
        overlay_control = null
