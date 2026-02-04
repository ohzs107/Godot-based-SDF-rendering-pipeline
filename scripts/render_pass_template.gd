@tool
class_name RenderPassTemplate
extends Node
## 渲染 Pass 模板基类
## 封装 shader、纹理、缓冲区、管线等 GPU 资源的创建和管理
## 可挂载到场景节点，通过编辑器配置渲染参数
## 支持 Compute Shader + Fragment Shader 组合渲染

# ==================== 导出属性（编辑器可配置） ====================

@export_group("Shaders")
## Fragment/Vertex Shader 文件路径（默认使用 triangle.glsl）
@export_file("*.glsl") var fragment_shader_path: String = "res://shaders/triangle.glsl"
## Compute Shader 文件路径（可选，留空则不使用 Compute）
@export_file("*.glsl") var compute_shader_path: String = ""

@export_group("Virtual Texturing")
@export_range(32, 1024, 32) var atlas_size: int = 128
## Page Table 尺寸（支持非立方体，xyz 分别设置，最长边用于立方体映射）
@export var page_table_size: Vector3i = Vector3i(64, 64, 64)
@export_range(2, 8, 2) var block_size: int = 4

@export_group("Rendering")
## 清屏颜色
@export var clear_color: Color = Color(0.2, 0.2, 0.2, 1.0)
## 是否启用深度测试
@export var enable_depth_test: bool = false
## 是否启用线框模式
@export var wireframe_mode: bool = false
## 剔除模式
@export_enum("Disabled", "Front", "Back") var cull_mode: int = 0
@export_group("World Transform")
@export var world_position: Vector3 = Vector3.ZERO
@export var world_rotation: Vector3 = Vector3.ZERO
@export var world_scale: Vector3 = Vector3.ONE

@export_group("SDF Options")
@export var sdf_is_static: bool = false

@export_group("LOD Settings")
## LOD 距离阈值（世界空间距离）
## x=LOD0, y=LOD1, z=LOD2, w=LOD3
## 距离 > threshold 时使用对应 LOD 级别
@export var lod_distances: Vector4 = Vector4(5.0, 10.0, 20.0, 40.0)
# ==================== 内部变量 ====================

var rd: RenderingDevice
var is_initialized: bool = false
var has_compute_shader: bool = false
var compute_executed: bool = false

# Shader 编译器
var fragment_compiler: Compile_FragmentShader
var compute_compiler: Compile_ComputeShader

# GPU 资源
var data_atlas: RID
var page_table: RID
var sparse_index: RID  # 稀疏索引纹理（page_table_size / 4）
var allocator_buffer: RID
var bbox_buffer: RID
var matrix_buffer: RID
var sampler: RID

# Matrix 计算实例
var matrix: Matrix

# 包围盒顶点缓存（避免每帧 GPU 同步读取）
var cached_bbox_vertices: PackedVector3Array
var bbox_vertices_dirty: bool = true

# 常量
const MAX_DEBUG_BBOXES = 100
const BBOX_BUFFER_SIZE = 16 + (MAX_DEBUG_BBOXES * 48)  # 48 bytes per bbox: min(16) + max(16) + transform(16)
const MATRIX_BUFFER_SIZE = 400  # 384 + 16 (lod_distances)

# ==================== 生命周期 ====================

func _init() -> void:
	# 创建 Matrix 实例
	matrix = Matrix.new()
	matrix.page_table_size = page_table_size

func _ready() -> void:
	_sync_matrix_params()

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		# 在引擎退出时，GPU 资源可能已被引擎释放
		# 只重置引用，不尝试释放（避免 invalid ID 错误）
		_reset_all_rids()

## 初始化渲染 Pass
func initialize(p_rd: RenderingDevice, fb_format: int) -> bool:
	rd = p_rd
	if not rd:
		push_error("RenderPassTemplate: RenderingDevice is null")
		return false
	
	# 创建虚拟纹理资源
	if not _create_virtual_textures():
		return false
	
	sampler = rd.sampler_create(RDSamplerState.new())
	
	# 创建 Compute Shader（可选）
	if not compute_shader_path.is_empty():
		compute_compiler = Compile_ComputeShader.new()
		if compute_compiler.initialize(rd, compute_shader_path, _build_compute_uniforms()):
			compute_compiler.dispatch_size = page_table_size
			has_compute_shader = true
		else:
			push_warning("RenderPassTemplate: Failed to create compute shader")
			compute_compiler = null
	
	# 创建 Fragment Shader（使用 3D 顶点用于包围盒渲染）
	fragment_compiler = Compile_FragmentShader.new()
	fragment_compiler.wireframe_mode = wireframe_mode
	fragment_compiler.cull_mode = cull_mode
	fragment_compiler.enable_depth_test = enable_depth_test
	fragment_compiler.enable_depth_write = enable_depth_test  # 深度测试通常伴随深度写入
	fragment_compiler.use_3d_vertices = true  # 使用 3D 包围盒顶点
	fragment_compiler.max_vertex_count = 216  # 6 个包围盒 × 36 个三角形顶点
	
	if not fragment_compiler.initialize(rd, fragment_shader_path, fb_format, _build_fragment_uniforms()):
		push_error("RenderPassTemplate: Failed to create fragment shader")
		return false
	
	is_initialized = true
	return true

## 清理所有 GPU 资源
func cleanup() -> void:
	if not is_initialized:
		return
	is_initialized = false
	
	if fragment_compiler:
		fragment_compiler.cleanup()
		fragment_compiler = null
	if compute_compiler:
		compute_compiler.cleanup()
		compute_compiler = null
	
	if rd:
		for rid in [data_atlas, page_table, sparse_index, allocator_buffer, bbox_buffer, matrix_buffer]:
			if rid and rid.is_valid():
				rd.free_rid(rid)
	
	_reset_all_rids()

## 重置所有 RID 引用（不释放，仅置空）
func _reset_all_rids() -> void:
	fragment_compiler = null
	compute_compiler = null
	sampler = RID()
	data_atlas = RID()
	page_table = RID()
	sparse_index = RID()
	allocator_buffer = RID()
	bbox_buffer = RID()
	matrix_buffer = RID()
	has_compute_shader = false

# ==================== 渲染接口 ====================

## 重置静态 SDF 状态，强制重新计算
func invalidate_static_sdf() -> void:
	compute_executed = false
	bbox_vertices_dirty = true

## 检查是否需要执行 compute shader
func needs_compute() -> bool:
	if not has_compute_shader:
		return false
	# 静态 SDF 已执行过，不需要再次计算
	if sdf_is_static and compute_executed:
		return false
	return true

## 检查是否为静态已执行状态
func is_static_computed() -> bool:
	return sdf_is_static and compute_executed

## 执行渲染（Compute + Fragment）
func render(screen_buffer: RID, push_constant_data: PackedByteArray = PackedByteArray()) -> void:
	if not is_initialized:
		return
	
	_update_matrix_buffer()
	
	var push_data = push_constant_data
	if push_data.is_empty():
		push_data = build_push_constants()
	
	# Compute Shader: 静态 SDF 只执行一次，非静态每帧执行
	if needs_compute():
		_dispatch_compute(push_data)
		compute_executed = true
		bbox_vertices_dirty = true
	
	# 包围盒顶点: 仅在 compute 执行后更新一次（避免每帧 GPU 同步读取）
	if bbox_vertices_dirty:
		_update_bbox_vertices()
		bbox_vertices_dirty = false
	
	fragment_compiler.render(screen_buffer, push_data, [clear_color])

## 不清屏的渲染（用于叠加渲染）
func render_no_clear(screen_buffer: RID, push_constant_data: PackedByteArray = PackedByteArray()) -> void:
	if not is_initialized:
		return
	
	_update_matrix_buffer()
	
	var push_data = push_constant_data
	if push_data.is_empty():
		push_data = build_push_constants()
	
	# Compute Shader: 与 render() 共享状态，静态 SDF 只执行一次
	if needs_compute():
		_dispatch_compute(push_data)
		compute_executed = true
		bbox_vertices_dirty = true
	
	# 包围盒顶点: 仅在 compute 执行后更新一次
	if bbox_vertices_dirty:
		_update_bbox_vertices()
		bbox_vertices_dirty = false
	
	fragment_compiler.render_no_clear(screen_buffer, push_data)

# ==================== Matrix 相关 ====================

## 设置相机参数
func set_camera_params(pos: Vector3, forward: Vector3, up: Vector3, fov: float, aspect: float, viewport: Vector2i = Vector2i(1920, 1080)) -> void:
	if matrix:
		matrix.camera_pos = pos
		matrix.camera_forward = forward
		matrix.camera_up = up
		matrix.fov = fov
		matrix.aspect = aspect
		matrix.set_viewport_size(viewport)

## 构建 Push Constants
func build_push_constants(time: float = -1.0) -> PackedByteArray:
	_sync_matrix_params()
	if time < 0.0:
		time = Time.get_ticks_msec() / 1000.0
	matrix.time = time
	
	var buffer = PackedByteArray()
	# packed0: time, aspect, fov, far_plane (16 bytes)
	buffer.append_array(PackedFloat32Array([time, matrix.aspect, matrix.fov, matrix.far_plane]).to_byte_array())
	# packed1: atlas_size, page_table_size.x, page_table_size.y, page_table_size.z (16 bytes)
	buffer.append_array(PackedInt32Array([atlas_size, page_table_size.x, page_table_size.y, page_table_size.z]).to_byte_array())
	# 矩阵数据 (96 bytes) - 总计 128 bytes (16 + 16 + 96)
	buffer.append_array(matrix.build_matrix_push_constants())
	return buffer

# ==================== 内部方法 ====================

func _sync_matrix_params() -> void:
	if not matrix:
		matrix = Matrix.new()
	matrix.world_pos = world_position
	matrix.world_rot = world_rotation
	matrix.world_scl = world_scale
	matrix.page_table_size = page_table_size
	matrix.lod_distances = lod_distances

func _update_matrix_buffer() -> void:
	if not matrix_buffer.is_valid():
		return
	_sync_matrix_params()
	rd.buffer_update(matrix_buffer, 0, MATRIX_BUFFER_SIZE, matrix.build_matrix_buffer())

func _create_uniform(type: RenderingDevice.UniformType, binding: int, ids: Array[RID]) -> RDUniform:
	var uniform = RDUniform.new()
	uniform.uniform_type = type
	uniform.binding = binding
	for id in ids:
		uniform.add_id(id)
	return uniform
func _build_fragment_uniforms() -> Array[RDUniform]:
	var uniforms: Array[RDUniform] = []
	if data_atlas.is_valid() and page_table.is_valid() and sparse_index.is_valid() and sampler.is_valid():
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 0, [sampler, data_atlas]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, [sampler, page_table]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 2, [bbox_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 3, [matrix_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 4, [sampler, sparse_index]))
		# LOD 纹理绑定 (binding 5-8)，基类使用 page_table 作为占位符
		# 子类可以重写此方法提供实际的 LOD 纹理
		for i in range(4):
			uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 5 + i, [sampler, page_table]))
	return uniforms

func _build_compute_uniforms() -> Array[RDUniform]:
	var uniforms: Array[RDUniform] = []
	if data_atlas.is_valid() and page_table.is_valid() and sparse_index.is_valid() and allocator_buffer.is_valid():
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 0, [data_atlas]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 1, [page_table]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 2, [allocator_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 3, [bbox_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 4, [sparse_index]))
	return uniforms

func _build_bbox_reset_data() -> PackedByteArray:
	var data = PackedByteArray()
	# Header: 包围盒计数器（初始化为0）+ padding
	data.append_array(PackedInt32Array([0, 0, 0, 0]).to_byte_array())
	# 每个包围盒 48 字节：min(16) + max(16) + transform(16)
	for i in range(MAX_DEBUG_BBOXES):
		# bb_min: (x, y, z, scale.x) 初始化为 page_table_size
		data.append_array(PackedInt32Array([page_table_size.x, page_table_size.y, page_table_size.z, 0]).to_byte_array())
		# bb_max: (x, y, z, scale.y) 初始化为 0
		data.append_array(PackedInt32Array([0, 0, 0, 0]).to_byte_array())
		# transform: (offset.x, offset.y, offset.z, scale.z) 初始化为 0
		data.append_array(PackedInt32Array([0, 0, 0, 0]).to_byte_array())
	return data

func _create_virtual_textures() -> bool:
	# Data Atlas
	var atlas_format = RDTextureFormat.new()
	atlas_format.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
	atlas_format.width = atlas_size
	atlas_format.height = atlas_size
	atlas_format.depth = atlas_size
	atlas_format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
	atlas_format.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	data_atlas = rd.texture_create(atlas_format, RDTextureView.new())
	if not data_atlas.is_valid():
		push_error("RenderPassTemplate: Failed to create data_atlas")
		return false
	
	# Page Table（支持非立方体尺寸）
	var page_format = RDTextureFormat.new()
	page_format.format = RenderingDevice.DATA_FORMAT_R32_UINT
	page_format.width = page_table_size.x
	page_format.height = page_table_size.y
	page_format.depth = page_table_size.z
	page_format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	page_format.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	page_table = rd.texture_create(page_format, RDTextureView.new())
	if not page_table.is_valid():
		push_error("RenderPassTemplate: Failed to create page_table")
		return false
	
	# Sparse Index（稀疏索引纹理，大小为 page_table_size / 4，向上取整）
	# 每个体素对应 page_table 的 4×4×4 区域，用于加速空间跳过
	var sparse_index_size_x = maxi(1, (page_table_size.x + 3) / 4)
	var sparse_index_size_y = maxi(1, (page_table_size.y + 3) / 4)
	var sparse_index_size_z = maxi(1, (page_table_size.z + 3) / 4)
	var sparse_format = RDTextureFormat.new()
	sparse_format.format = RenderingDevice.DATA_FORMAT_R32_UINT  # 与 page_format 一致
	sparse_format.width = sparse_index_size_x
	sparse_format.height = sparse_index_size_y
	sparse_format.depth = sparse_index_size_z
	sparse_format.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	sparse_format.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	sparse_index = rd.texture_create(sparse_format, RDTextureView.new())
	if not sparse_index.is_valid():
		push_error("RenderPassTemplate: Failed to create sparse_index")
		return false
	
	# Buffers
	allocator_buffer = rd.storage_buffer_create(4, PackedByteArray([0, 0, 0, 0]))
	bbox_buffer = rd.storage_buffer_create(BBOX_BUFFER_SIZE, _build_bbox_reset_data())
	
	var initial_matrix_data = PackedByteArray()
	initial_matrix_data.resize(MATRIX_BUFFER_SIZE)
	initial_matrix_data.fill(0)
	matrix_buffer = rd.storage_buffer_create(MATRIX_BUFFER_SIZE, initial_matrix_data)
	
	if not allocator_buffer.is_valid() or not bbox_buffer.is_valid() or not matrix_buffer.is_valid():
		push_error("RenderPassTemplate: Failed to create buffers")
		return false
	
	return true

func _dispatch_compute(push_constant_data: PackedByteArray) -> void:
	if not compute_compiler:
		return
	
	# 重置计数器和缓冲区
	rd.buffer_update(allocator_buffer, 0, 4, PackedByteArray([1, 0, 0, 0]))
	rd.buffer_update(bbox_buffer, 0, BBOX_BUFFER_SIZE, _build_bbox_reset_data())
	rd.texture_clear(page_table, Color(0, 0, 0, 0), 0, 1, 0, 1)
	rd.texture_clear(sparse_index, Color(0, 0, 0, 0), 0, 1, 0, 1)
	
	compute_compiler.dispatch(push_constant_data)

## 从 bbox_buffer 读取包围盒数据并更新顶点缓冲区
## 注意：此函数包含 GPU 同步读取操作，应避免每帧调用
func _update_bbox_vertices() -> void:
	if not bbox_buffer.is_valid() or not fragment_compiler:
		return
	
	# GPU 同步读取（昂贵操作，仅在 compute 执行后调用一次）
	var bbox_data = rd.buffer_get_data(bbox_buffer, 0, BBOX_BUFFER_SIZE)
	if bbox_data.size() < 16:
		cached_bbox_vertices = PackedVector3Array()
		fragment_compiler.vertex_count = 0
		return
	
	# 使用 BoundingBox 工具类解析数据
	var bbox_count = BoundingBox.get_bbox_count_from_buffer(bbox_data)
	if bbox_count == 0:
		cached_bbox_vertices = PackedVector3Array()
		fragment_compiler.vertex_count = 0
		return
	
	# 遍历所有包围盒并合并顶点
	cached_bbox_vertices = PackedVector3Array()
	for i in range(bbox_count):
		var bbox = BoundingBox.from_gpu_buffer(bbox_data, i)
		if bbox != null:
			cached_bbox_vertices.append_array(bbox.generate_cube_vertices())
	
	if cached_bbox_vertices.is_empty():
		fragment_compiler.vertex_count = 0
		return
	
	fragment_compiler.update_vertex_data(cached_bbox_vertices)
