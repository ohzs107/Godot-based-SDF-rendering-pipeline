@tool
class_name Compile_FragmentShader
extends RefCounted
## Fragment Shader 编译和渲染管理类
## 负责 Fragment/Vertex Shader 的编译、管线创建和渲染执行

# ==================== GPU 资源 ====================

var rd: RenderingDevice
var shader: RID
var pipeline: RID
var vertex_buffer: RID
var vertex_array: RID
var uniform_set: RID
var sampler: RID

var is_initialized: bool = false

# 错误报告控制
var _error_reported: bool = false  # 防止重复报错

# ==================== 配置参数 ====================

## Shader 文件路径
var shader_path: String = ""

## 渲染状态配置
var wireframe_mode: bool = false
var cull_mode: int = 0  # 0=Disabled, 1=Front, 2=Back
var enable_depth_test: bool = false
var enable_depth_write: bool = false

## 顶点配置
var use_3d_vertices: bool = false  # true=vec3, false=vec2
var primitive_type: int = RenderingDevice.RENDER_PRIMITIVE_TRIANGLES
var vertex_count: int = 3  # 当前顶点数量
var max_vertex_count: int = 36  # 最大顶点数量（包围盒需要36个三角形顶点）

# ==================== 初始化 ====================

## 初始化 Fragment Shader
## @param p_rd: RenderingDevice 实例
## @param p_shader_path: Shader 文件路径
## @param fb_format: Framebuffer 格式
## @param uniforms: Uniform 绑定数组 [RDUniform, ...]
## @return: 是否成功
func initialize(p_rd: RenderingDevice, p_shader_path: String, fb_format: int, uniforms: Array[RDUniform] = []) -> bool:
	rd = p_rd
	shader_path = p_shader_path
	_error_reported = false  # 重置错误报告标志
	
	if not rd:
		push_error("Compile_FragmentShader: RenderingDevice is null")
		return false
	
	if shader_path.is_empty():
		push_error("Compile_FragmentShader: Shader path is empty")
		return false
	
	# 编译 Shader
	if not _compile_shader():
		return false
	
	# 创建顶点数据
	if not _create_vertex_data():
		return false
	
	# 创建 Sampler
	sampler = rd.sampler_create(RDSamplerState.new())
	
	# 创建 Uniform Set（如果提供了 uniforms）
	if uniforms.size() > 0:
		uniform_set = rd.uniform_set_create(uniforms, shader, 0)
		if not uniform_set.is_valid():
			push_error("Compile_FragmentShader: Failed to create uniform set")
			return false
	
	# 创建渲染管线
	if not _create_pipeline(fb_format):
		return false
	
	is_initialized = true
	return true

## 设置 Uniform Set（初始化后调用）
func set_uniform_set(uniforms: Array[RDUniform]) -> bool:
	if not rd or not shader.is_valid():
		return false
	uniform_set = rd.uniform_set_create(uniforms, shader, 0)
	return uniform_set.is_valid()

# ==================== 渲染执行 ====================

## 执行渲染（清屏）
func render(screen_buffer: RID, push_constant_data: PackedByteArray, clear_colors: Array[Color]) -> void:
	if not is_initialized or not rd:
		return
	
	# 同时清除颜色和深度缓冲区
	# Godot 4.3+ 使用反向深度：近=1.0，远=0.0
	# 深度清除为 0.0（最远），确保深度测试正常工作
	var color_action = RenderingDevice.INITIAL_ACTION_CLEAR
	var depth_action = RenderingDevice.INITIAL_ACTION_CLEAR if enable_depth_test else RenderingDevice.INITIAL_ACTION_KEEP
	
	var draw_list = rd.draw_list_begin(
		screen_buffer,
		color_action,
		clear_colors,
		depth_action,
		0.0  # 反向深度清除值（最远）
	)
	_execute_draw(draw_list, push_constant_data)
	rd.draw_list_end()

## 执行渲染（不清屏，用于叠加渲染）
func render_no_clear(screen_buffer: RID, push_constant_data: PackedByteArray) -> void:
	if not is_initialized or not rd:
		return
	
	# 保留颜色和深度缓冲区内容
	var draw_list = rd.draw_list_begin(
		screen_buffer,
		RenderingDevice.INITIAL_ACTION_KEEP,
		[],
		RenderingDevice.INITIAL_ACTION_KEEP,
		1.0
	)
	_execute_draw(draw_list, push_constant_data)
	rd.draw_list_end()

## 内部绘制执行
func _execute_draw(draw_list: int, push_constant_data: PackedByteArray) -> void:
	rd.draw_list_bind_render_pipeline(draw_list, pipeline)
	rd.draw_list_bind_vertex_array(draw_list, vertex_array)
	
	if uniform_set.is_valid():
		rd.draw_list_bind_uniform_set(draw_list, uniform_set, 0)
	
	if push_constant_data.size() > 0:
		rd.draw_list_set_push_constant(draw_list, push_constant_data, push_constant_data.size())
	
	rd.draw_list_draw(draw_list, false, 1, vertex_count)

# ==================== 清理 ====================

## 清理所有 GPU 资源
func cleanup() -> void:
	if not is_initialized:
		return
	is_initialized = false
	
	if not rd:
		_reset_rids()
		return
	
	shader = _free_rid(shader)
	pipeline = _free_rid(pipeline)
	vertex_buffer = _free_rid(vertex_buffer)
	vertex_array = _free_rid(vertex_array)
	uniform_set = _free_rid(uniform_set)
	sampler = _free_rid(sampler)

## 重置 RID（不释放）
func _reset_rids() -> void:
	shader = RID()
	pipeline = RID()
	vertex_buffer = RID()
	vertex_array = RID()
	uniform_set = RID()
	sampler = RID()

## 安全释放 RID
func _free_rid(rid: RID) -> RID:
	if rid == null or not rid.is_valid() or not rd:
		return RID()
	rd.free_rid(rid)
	return RID()

## 编译错误时退出程序
func _quit_on_error(error_msg: String) -> void:
	print("FATAL ERROR: " + error_msg)
	print("Exiting program due to shader compilation failure...")
	
	# 尝试获取场景树并退出
	if Engine.has_singleton("SceneTree"):
		var tree = Engine.get_singleton("SceneTree")
		if tree:
			tree.quit(1)  # 退出码1表示错误退出
	else:
		# 如果无法获取场景树，强制退出
		OS.crash("Shader compilation failed: " + error_msg)

# ==================== 内部方法 ====================

## 编译 Shader
func _compile_shader() -> bool:
	var shader_file: RDShaderFile = load(shader_path)
	if not shader_file:
		push_error("Compile_FragmentShader: Failed to load shader: " + shader_path)
		return false
	
	var spirv = shader_file.get_spirv()
	
	# 检查编译错误
	var vertex_error = spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_VERTEX)
	if not vertex_error.is_empty() and not _error_reported:
		_error_reported = true
		var full_error = "Compile_FragmentShader: Vertex shader compile error in: " + shader_path + "\n" + vertex_error
		push_error(full_error)
		print(full_error)  # 确保控制台显示错误
		#_quit_on_error(full_error)
		return false
	
	var fragment_error = spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_FRAGMENT)
	if not fragment_error.is_empty() and not _error_reported:
		_error_reported = true
		var full_error = "Compile_FragmentShader: Fragment shader compile error in: " + shader_path + "\n" + fragment_error
		push_error(full_error)
		print(full_error)  # 确保控制台显示错误
		#_quit_on_error(full_error)
		return false
	
	shader = rd.shader_create_from_spirv(spirv)
	if not shader.is_valid() and not _error_reported:
		_error_reported = true
		var error_msg = "Compile_FragmentShader: Failed to create shader from: " + shader_path
		push_error(error_msg)
		return false
	
	return true

## 创建顶点数据（支持 2D 全屏三角形或 3D 包围盒顶点）
func _create_vertex_data() -> bool:
	var vertex_attr = RDVertexAttribute.new()
	vertex_attr.frequency = RenderingDevice.VERTEX_FREQUENCY_VERTEX
	vertex_attr.location = 0
	vertex_attr.offset = 0
	
	var vertex_data: PackedByteArray
	var vertex_format: int
	
	if use_3d_vertices:
		# 3D 顶点格式 (vec3)
		vertex_attr.format = RenderingDevice.DATA_FORMAT_R32G32B32_SFLOAT
		vertex_attr.stride = 4 * 3  # 12 bytes per vertex
		vertex_format = rd.vertex_format_create([vertex_attr])
		
		# 创建空的顶点缓冲区（预分配最大空间）
		var buffer_size = max_vertex_count * 3 * 4  # max_vertices * 3 floats * 4 bytes
		vertex_data = PackedByteArray()
		vertex_data.resize(buffer_size)
		vertex_data.fill(0)
		vertex_count = 0
	else:
		# 2D 顶点格式 (vec2) - 全屏三角形
		vertex_attr.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
		vertex_attr.stride = 4 * 2  # 8 bytes per vertex
		vertex_format = rd.vertex_format_create([vertex_attr])
		
		vertex_data = PackedFloat32Array([
			-1.0, -1.0,
			3.0, -1.0,
			-1.0, 3.0,
		]).to_byte_array()
		vertex_count = 3
		max_vertex_count = 3
	
	vertex_buffer = rd.vertex_buffer_create(vertex_data.size(), vertex_data, false)
	if not vertex_buffer.is_valid():
		push_error("Compile_FragmentShader: Failed to create vertex buffer")
		return false
	
	vertex_array = rd.vertex_array_create(max_vertex_count, vertex_format, [vertex_buffer])
	if not vertex_array.is_valid():
		push_error("Compile_FragmentShader: Failed to create vertex array")
		return false
	
	return true

## 更新顶点数据（用于动态包围盒顶点）
## @param vertices: PackedVector3Array 或 PackedFloat32Array
## @return: 是否成功
func update_vertex_data(vertices: PackedVector3Array) -> bool:
	if not rd or not vertex_buffer.is_valid():
		return false
	
	if vertices.size() > max_vertex_count:
		push_warning("Compile_FragmentShader: Vertex count exceeds max (%d > %d)" % [vertices.size(), max_vertex_count])
		return false
	
	# 转换为字节数组
	var float_array = PackedFloat32Array()
	for v in vertices:
		float_array.append(v.x)
		float_array.append(v.y)
		float_array.append(v.z)
	
	var byte_data = float_array.to_byte_array()
	rd.buffer_update(vertex_buffer, 0, byte_data.size(), byte_data)
	vertex_count = vertices.size()
	return true

## 创建渲染管线
func _create_pipeline(fb_format: int) -> bool:
	var vertex_attr = RDVertexAttribute.new()
	vertex_attr.frequency = RenderingDevice.VERTEX_FREQUENCY_VERTEX
	vertex_attr.location = 0
	vertex_attr.offset = 0
	
	if use_3d_vertices:
		vertex_attr.format = RenderingDevice.DATA_FORMAT_R32G32B32_SFLOAT
		vertex_attr.stride = 4 * 3
	else:
		vertex_attr.format = RenderingDevice.DATA_FORMAT_R32G32_SFLOAT
		vertex_attr.stride = 4 * 2
	
	var vertex_format = rd.vertex_format_create([vertex_attr])
	
	# 光栅化状态
	var rasterization_state = RDPipelineRasterizationState.new()
	rasterization_state.wireframe = wireframe_mode
	rasterization_state.cull_mode = cull_mode
	rasterization_state.enable_depth_clamp = false
	rasterization_state.line_width = 1.0
	rasterization_state.front_face = RenderingDevice.POLYGON_FRONT_FACE_CLOCKWISE
	rasterization_state.depth_bias_enabled = false
	
	# 多重采样状态
	var multisample_state = RDPipelineMultisampleState.new()
	multisample_state.enable_sample_shading = false
	multisample_state.sample_count = RenderingDevice.TEXTURE_SAMPLES_1
	multisample_state.min_sample_shading = 1.0
	
	# 深度模板状态
	var depth_stencil_state = RDPipelineDepthStencilState.new()
	depth_stencil_state.enable_depth_test = enable_depth_test
	depth_stencil_state.enable_depth_write = enable_depth_write
	if enable_depth_test:
		# Godot 4.3+ 使用反向深度缓冲区：近=1.0，远=0.0
		# 所以使用 GREATER_OR_EQUAL（更大的深度值=更近）
		depth_stencil_state.depth_compare_operator = RenderingDevice.COMPARE_OP_GREATER_OR_EQUAL
	
	# 颜色混合状态（启用 Alpha 混合以支持多 Pass 叠加）
	var color_blend_state = RDPipelineColorBlendState.new()
	var attachment = RDPipelineColorBlendStateAttachment.new()
	attachment.enable_blend = true
	attachment.write_a = true
	attachment.write_b = true
	attachment.write_g = true
	attachment.write_r = true
	attachment.alpha_blend_op = RenderingDevice.BLEND_OP_ADD
	attachment.color_blend_op = RenderingDevice.BLEND_OP_ADD
	attachment.src_color_blend_factor = RenderingDevice.BLEND_FACTOR_SRC_ALPHA
	attachment.dst_color_blend_factor = RenderingDevice.BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
	attachment.src_alpha_blend_factor = RenderingDevice.BLEND_FACTOR_ONE
	attachment.dst_alpha_blend_factor = RenderingDevice.BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
	color_blend_state.attachments.push_back(attachment)
	color_blend_state.enable_logic_op = false
	color_blend_state.logic_op = RenderingDevice.LOGIC_OP_COPY
	
	pipeline = rd.render_pipeline_create(
		shader, fb_format, vertex_format, primitive_type,
		rasterization_state, multisample_state, depth_stencil_state, color_blend_state,
		0, 0, []
	)
	
	if not pipeline.is_valid():
		push_error("Compile_FragmentShader: Failed to create render pipeline")
		return false
	
	return true

# ==================== Getter ====================

func get_shader() -> RID:
	return shader

func get_sampler() -> RID:
	return sampler
