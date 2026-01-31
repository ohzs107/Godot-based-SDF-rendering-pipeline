@tool
extends CompositorEffect
class_name CustomizedPipelineV2
## Customized Pipeline V2
## 使用模块化的 RenderPass 模板系统实现自定义渲染管线
## 渲染队列由 SceneRenderQueue 脚本管理（基于视锥体裁剪）
## 每个 RenderPass 自己管理 Compute Shader 和纹理资源

var rd: RenderingDevice

# Framebuffer 相关
var image_texture: RID
var depth_texture: RID
var screen_buffer: RID
var fb_format: int = -1

# 共享的包围盒缓冲区（所有 RenderPass 共用）
var shared_bbox_buffer: RID
const MAX_DEBUG_BBOXES = 100
const BBOX_BUFFER_SIZE = 16 + (MAX_DEBUG_BBOXES * 32)

# ==================== 全局渲染队列管理 ====================

## 全局渲染 Pass 队列（所有 CustomizedPipelineV2 实例共享）
## 其他脚本可以通过 CustomizedPipelineV2.render_pass_queue 访问和修改
static var render_pass_queue: Array[RenderPassTemplate] = []

## 获取全局渲染队列的引用（方便其他脚本使用）
static func get_render_pass_queue() -> Array[RenderPassTemplate]:
	return render_pass_queue

## 添加渲染 pass 到全局队列
static func add_render_pass(render_pass: RenderPassTemplate) -> void:
	if render_pass and render_pass not in render_pass_queue:
		render_pass_queue.append(render_pass)

## 从全局队列移除渲染 pass
static func remove_render_pass(render_pass: RenderPassTemplate) -> void:
	render_pass_queue.erase(render_pass)

## 清空全局渲染队列
static func clear_render_pass_queue() -> void:
	render_pass_queue.clear()

## 获取队列中的渲染 pass 数量
static func get_render_pass_count() -> int:
	return render_pass_queue.size()

# ==================== 实例变量 ====================

## 是否已初始化渲染资源
var is_initialized: bool = false

func _free_rid(rid: RID) -> void:
	if rid.is_valid() and rd:
		rd.free_rid(rid)

## 构建 bbox 重置/初始化数据
func _build_bbox_reset_data() -> PackedByteArray:
	var data = PackedByteArray()
	# 第一个包围盒：包围盒计数器（初始化为0）+ padding
	data.append_array(PackedInt32Array([0, 0, 0, 0]).to_byte_array())
	# 为每个可能的包围盒预留空间（bb_min + bb_max = 8个int32）
	for i in range(MAX_DEBUG_BBOXES):
		# bb_min: 初始化为最大值（使用固定值64）
		data.append_array(PackedInt32Array([64, 64, 64, 0]).to_byte_array())
		# bb_max: 初始化为最小值
		data.append_array(PackedInt32Array([0, 0, 0, 0]).to_byte_array())
	return data

## 创建共享的 bbox 缓冲区
func _create_shared_bbox_buffer() -> bool:
	shared_bbox_buffer = rd.storage_buffer_create(BBOX_BUFFER_SIZE, _build_bbox_reset_data())
	if not shared_bbox_buffer.is_valid():
		push_error("CustomizedPipelineV2: Failed to create shared_bbox_buffer")
		return false
	return true

## 重置共享 bbox 缓冲区（每帧调用）
func _reset_shared_bbox_buffer() -> void:
	if shared_bbox_buffer.is_valid():
		var bbox_reset_data = _build_bbox_reset_data()
		rd.buffer_update(shared_bbox_buffer, 0, BBOX_BUFFER_SIZE, bbox_reset_data)

# ==================== 初始化 ====================

func _init():
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		# 内联清理逻辑，避免在对象销毁时调用成员函数
		# 注意：不清理全局队列，只清理实例资源
		is_initialized = false
		
		if rd:
			if screen_buffer.is_valid() and rd.framebuffer_is_valid(screen_buffer):
				rd.free_rid(screen_buffer)
			if shared_bbox_buffer.is_valid():
				rd.free_rid(shared_bbox_buffer)
		
		screen_buffer = RID()
		shared_bbox_buffer = RID()
		rd = null

## 清理 Pipeline 自身的资源（不包括 RenderPassTemplate 节点）
func _cleanup_pipeline_resources() -> void:
	# 注意：不清理全局队列，只清理实例状态
	is_initialized = false
	
	if not rd:
		return
	
	# 清理 Framebuffer
	if screen_buffer.is_valid() and rd.framebuffer_is_valid(screen_buffer):
		rd.free_rid(screen_buffer)
	screen_buffer = RID()
	
	# 清理共享 bbox 缓冲区
	if shared_bbox_buffer.is_valid():
		rd.free_rid(shared_bbox_buffer)
	shared_bbox_buffer = RID()

func _initialize_rendering(render_scene_buffers: RenderSceneBuffersRD) -> void:
	rd = RenderingServer.get_rendering_device()
	
	# === 1. 创建 Framebuffer ===
	image_texture = render_scene_buffers.get_color_texture()
	depth_texture = render_scene_buffers.get_depth_texture()
	screen_buffer = rd.framebuffer_create([image_texture, depth_texture])
	fb_format = rd.framebuffer_get_format(screen_buffer)
	
	# === 2. 创建共享的 bbox 缓冲区 ===
	if not _create_shared_bbox_buffer():
		push_error("CustomizedPipelineV2: Failed to create shared bbox buffer")
		return
	
	# 标记初始化完成（渲染队列由 SceneRenderQueue 管理）
	is_initialized = true

# ==================== 渲染队列初始化 ====================

## 初始化渲染队列中未初始化的 RenderPass
## 由 SceneRenderQueue 负责添加 RenderPass 到队列，此函数只负责初始化 GPU 资源
func _initialize_render_passes_in_queue() -> void:
	for render_pass in render_pass_queue:
		if render_pass and is_instance_valid(render_pass):
			if not render_pass.is_initialized:
				if render_pass.initialize(rd, fb_format):
					print("CustomizedPipelineV2: Initialized render pass '%s'" % render_pass.name)
				else:
					push_warning("CustomizedPipelineV2: Failed to initialize render pass '%s'" % render_pass.name)

# ==================== 渲染回调 ====================

func _render_callback(callback_type: int, render_data: RenderData) -> void:
	if callback_type != EFFECT_CALLBACK_TYPE_POST_TRANSPARENT:
		return
	
	var render_scene_buffers: RenderSceneBuffersRD = render_data.get_render_scene_buffers()
	if not render_scene_buffers:
		return
	
	var size = render_scene_buffers.get_internal_size()
	if size.x == 0 and size.y == 0:
		return
	
	# 检查是否需要初始化 Pipeline 资源
	if not rd or not is_initialized:
		_initialize_rendering(render_scene_buffers)
		if not is_initialized:
			return
	else:
		# 检查 framebuffer 是否需要重建
		var new_image_texture = render_scene_buffers.get_color_texture()
		var new_depth_texture = render_scene_buffers.get_depth_texture()
		if new_image_texture != image_texture or new_depth_texture != depth_texture:
			image_texture = new_image_texture
			depth_texture = new_depth_texture
			if rd.framebuffer_is_valid(screen_buffer):
				rd.free_rid(screen_buffer)
			screen_buffer = rd.framebuffer_create([image_texture, depth_texture])
	
	# 如果全局队列为空，不执行渲染
	if render_pass_queue.is_empty():
		return
	
	# 初始化队列中未初始化的 RenderPass
	_initialize_render_passes_in_queue()
	
	# 开始渲染
	rd.draw_command_begin_label("Pipeline V2", Color(0.0, 1.0, 0.5, 1.0))
	
	# === 获取相机信息 ===
	var render_scene_data = render_data.get_render_scene_data()
	var cam_transform: Transform3D = render_scene_data.get_cam_transform()
	var cam_projection: Projection = render_scene_data.get_cam_projection()
	
	var cam_pos: Vector3 = cam_transform.origin
	var cam_forward: Vector3 = -cam_transform.basis.z
	var cam_up: Vector3 = cam_transform.basis.y
	var fov_rad: float = 2.0 * atan(1.0 / cam_projection[1][1])
	var aspect: float = 1.0 if size.y == 0 else float(size.x) / float(size.y)
	var time: float = Time.get_ticks_msec() / 1000.0
	var viewport_size: Vector2i = Vector2i(size.x, size.y)  # 精确视口尺寸

	

	# === 重置共享 bbox 缓冲区（每帧开始时）===
	_reset_shared_bbox_buffer()
	
	# === 批量执行渲染队列（每个 Pass 自己管理 Compute Shader）===
	_execute_render_queue(time, aspect, fov_rad, cam_pos, cam_forward, cam_up, viewport_size)
	
	rd.draw_command_end_label()
	
	# === 清空渲染队列（每帧结束） ===
	clear_render_pass_queue()

## 执行渲染队列中的所有 Pass
func _execute_render_queue(time: float, aspect: float, fov_rad: float,
						   cam_pos: Vector3, cam_forward: Vector3, cam_up: Vector3,
						   viewport_size: Vector2i) -> void:
	var is_first_pass = true
	
	for render_pass in render_pass_queue:
		if not render_pass or not is_instance_valid(render_pass):
			continue
		if not render_pass.is_initialized:
			continue
		
		# 设置相机参数到 RenderPass 的 Matrix 实例
		if render_pass.has_method("set_camera_params"):
			render_pass.set_camera_params(cam_pos, cam_forward, cam_up, fov_rad, aspect, viewport_size)
		
		# 构建 push constants
		# 使用 RenderPass 内置的 Matrix 构建 push constants
		var push_constants: PackedByteArray
		if render_pass.has_method("build_push_constants"):
			push_constants = render_pass.call("build_push_constants", time)
		else:
			# 使用通用 push constants（兼容旧版本）
			push_constants = _build_generic_push_constants(
				time, aspect, fov_rad, 
				render_pass.atlas_size, render_pass.page_table_size, render_pass.block_size,
				cam_pos, cam_forward, cam_up,
				render_pass.world_position, render_pass.world_rotation, render_pass.world_scale,
				0.1, 1000.0, viewport_size
			)
		
		# 第一个 Pass 清屏，后续 Pass 叠加渲染
		# render() 方法会自动执行 Compute Shader（如果有）
		if is_first_pass:
			render_pass.render(screen_buffer, push_constants)
			is_first_pass = false
		else:
			render_pass.render_no_clear(screen_buffer, push_constants)

## 构建通用 push constants（兼容旧版本，使用默认 near/far）
func _build_generic_push_constants(time: float, aspect: float, fov_rad: float,
								   p_atlas_size: int, p_page_table_size: int, p_block_size: int,
						   cam_pos: Vector3, cam_forward: Vector3, cam_up: Vector3,
						   world_pos: Vector3, world_rot: Vector3, world_scl: Vector3,
					   near_plane: float = 0.1, far_plane: float = 1000.0,
					   viewport_size: Vector2i = Vector2i(1920, 1080)) -> PackedByteArray:
	var buffer = PackedByteArray()
	# packed0: time, aspect, fov, near_plane (16 bytes)
	buffer.append_array(PackedFloat32Array([time, aspect, fov_rad, near_plane]).to_byte_array())
	# packed1: atlas_size, page_table_size, block_size, far_plane_bits (16 bytes)
	# far_plane 需要转换为 uint bits 存储
	var far_bytes = PackedFloat32Array([far_plane]).to_byte_array()
	var far_bits = far_bytes.decode_u32(0)
	buffer.append_array(PackedInt32Array([p_atlas_size, p_page_table_size, p_block_size, far_bits]).to_byte_array())
	# cam_pos: vec4 (16 bytes) - w = viewport_width
	buffer.append_array(PackedFloat32Array([cam_pos.x, cam_pos.y, cam_pos.z, float(viewport_size.x)]).to_byte_array())
	# cam_forward: vec4 (16 bytes) - w = viewport_height
	buffer.append_array(PackedFloat32Array([cam_forward.x, cam_forward.y, cam_forward.z, float(viewport_size.y)]).to_byte_array())
	# cam_up: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([cam_up.x, cam_up.y, cam_up.z, 0.0]).to_byte_array())
	# world_pos: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_pos.x, world_pos.y, world_pos.z, 0.0]).to_byte_array())
	# world_rot: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_rot.x, world_rot.y, world_rot.z, 0.0]).to_byte_array())
	# world_scl: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_scl.x, world_scl.y, world_scl.z, 0.0]).to_byte_array())
	
	return buffer
