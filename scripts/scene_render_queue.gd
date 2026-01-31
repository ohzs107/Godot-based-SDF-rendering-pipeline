@tool
class_name SceneRenderQueue
extends Node
## 场景渲染队列管理器
## 挂载到相机下，负责遍历场景中所有 RenderPassTemplate 节点
## 根据包围盒与视锥体的关系决定是否加入渲染队列

# ==================== 导出属性 ====================

@export_group("Culling Settings")
## 是否启用视锥体裁剪
@export var enable_frustum_culling: bool = true
## 最大渲染距离
@export var max_render_distance: float = 1000.0

@export_group("Debug")
## 是否显示调试信息
@export var debug_print: bool = true

# ==================== 内部变量 ====================

## 场景中所有 RenderPassTemplate 节点的缓存
var all_render_passes: Array[RenderPassTemplate] = []

## 缓存的相机引用
var _cached_camera: Camera3D = null

## 缓存的相机位置和方向
var _cam_pos: Vector3 = Vector3.ZERO
var _cam_forward: Vector3 = Vector3.FORWARD

## Matrix 实例（用于视锥体裁剪计算）
var _matrix: Matrix = null

## 是否已扫描场景
var _scene_scanned: bool = false

## 调试输出计时器
var _debug_timer: float = 0.0
const DEBUG_INTERVAL: float = 1.0

# ==================== 生命周期 ====================

func _init() -> void:
	_matrix = Matrix.new()

func _ready() -> void:
	# 在场景准备好后扫描
	call_deferred("_scan_scene")

func _process(_delta: float) -> void:
	# 更新调试计时器
	_debug_timer += _delta
	
	# 每帧更新渲染队列（基于相机位置和视锥体）
	if not _scene_scanned:
		return
	
	# 获取并缓存相机
	if not _cached_camera or not is_instance_valid(_cached_camera):
		_cached_camera = _get_parent_camera()
	if not _cached_camera:
		return
	
	# 更新相机位置和方向
	_cam_pos = _cached_camera.global_position
	_cam_forward = -_cached_camera.global_transform.basis.z
	
	# 确保 Matrix 实例存在并更新相机参数
	if not _matrix:
		_matrix = Matrix.new()
	_matrix.set_camera_from_camera3d(_cached_camera)
	
	# 更新渲染队列
	_update_render_queue()

# ==================== 场景扫描 ====================

## 扫描场景中所有 RenderPassTemplate 节点
func _scan_scene() -> void:
	all_render_passes.clear()
	
	var scene_root = get_tree().current_scene
	if scene_root:
		_scan_node_recursive(scene_root)
	
	_scene_scanned = true

## 递归扫描节点
func _scan_node_recursive(node: Node) -> void:
	if node is RenderPassTemplate:
		all_render_passes.append(node as RenderPassTemplate)
	
	for child in node.get_children():
		_scan_node_recursive(child)

## 重新扫描场景（可在运行时调用）
func rescan_scene() -> void:
	_scene_scanned = false
	_scan_scene()

# ==================== 相机获取 ====================

## 在场景中寻找相机组件
func _get_parent_camera() -> Camera3D:
	# 首先尝试获取当前视口的活跃相机
	var viewport = get_viewport()
	if viewport:
		var active_camera = viewport.get_camera_3d()
		if active_camera:
			return active_camera
	
	# 如果没有活跃相机，递归扫描场景查找第一个 Camera3D
	var scene_root = get_tree().current_scene
	if scene_root:
		return _find_camera_in_tree(scene_root)
	
	return null

## 递归查找场景树中的第一个相机
func _find_camera_in_tree(node: Node) -> Camera3D:
	if node is Camera3D:
		return node as Camera3D
	
	for child in node.get_children():
		var found = _find_camera_in_tree(child)
		if found:
			return found
	
	return null

# ==================== 渲染队列更新 ====================

## 更新渲染队列（基于视锥体裁剪并按距离排序）
func _update_render_queue() -> void:
	# 清空全局渲染队列
	CustomizedPipelineV2.clear_render_pass_queue()
	
	# 收集可见的 RenderPass 及其距离信息
	var visible_passes: Array[Dictionary] = []
	
	for render_pass in all_render_passes:
		if not render_pass or not is_instance_valid(render_pass):
			continue
		
		# 检测是否应该渲染
		if _is_render_pass_visible(render_pass):
			# 计算到相机的距离
			var distance = (render_pass.world_position - _cam_pos).length()
			visible_passes.append({
				"render_pass": render_pass,
				"distance": distance
			})
	
	# 按距离排序：最远的在前（distance 从大到小）
	visible_passes.sort_custom(func(a, b): return a.distance > b.distance)
	
	# 按排序后的顺序添加到渲染队列
	for pass_info in visible_passes:
		CustomizedPipelineV2.add_render_pass(pass_info.render_pass)

## 检测 RenderPass 是否可见（使用视锥体裁剪）
func _is_render_pass_visible(render_pass: RenderPassTemplate) -> bool:
	if not enable_frustum_culling:
		return true
	
	# 确保 Matrix 实例存在
	if not _matrix:
		_matrix = Matrix.new()
	
	# 创建包围盒（局部空间 [0, page_table_size]）
	var bbox = BoundingBox.from_page_table_size(render_pass.page_table_size)
	
	# 设置 Matrix 的物体变换参数
	_matrix.set_world_params(
		render_pass.world_position,
		render_pass.world_rotation,
		render_pass.world_scale,
		render_pass.page_table_size
	)
	
	# 使用 BoundingBox 进行视锥裁剪检测
	var is_visible = bbox.is_visible_in_frustum(_matrix, _cam_pos, max_render_distance)
	
	# 调试输出
	if debug_print and _debug_timer >= DEBUG_INTERVAL and is_visible:
		var cull_info = bbox.get_frustum_cull_info(_matrix, _cam_pos, max_render_distance)
		print("RenderPass '%s' visible: screen_min=%s, screen_max=%s" % [render_pass.name, cull_info.screen_min, cull_info.screen_max])
		_debug_timer = 0.0
	
	return is_visible

# ==================== 公共接口 ====================

## 手动添加 RenderPass 到扫描列表
func add_render_pass(render_pass: RenderPassTemplate) -> void:
	if render_pass and render_pass not in all_render_passes:
		all_render_passes.append(render_pass)

## 手动从扫描列表移除 RenderPass
func remove_render_pass(render_pass: RenderPassTemplate) -> void:
	all_render_passes.erase(render_pass)

## 获取当前可见的 RenderPass 数量
func get_visible_count() -> int:
	return CustomizedPipelineV2.get_render_pass_count()

## 获取总 RenderPass 数量
func get_total_count() -> int:
	return all_render_passes.size()
