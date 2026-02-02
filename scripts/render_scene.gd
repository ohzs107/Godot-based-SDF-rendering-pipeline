@tool
class_name RenderScene
extends RenderPassTemplate

# 简单的场景级渲染脚本，继承自 RenderPassTemplate
# - 默认启用 compute SDF（如果未指定 compute_shader_path）
# - 提供便捷的接口来触发 SDF 重生与修改 page_table 尺寸
# - 包含 4 级 LOD 纹理（1/4, 1/16, 1/64, 1/128）
# - LOD 纹理会分批进入 compute shader 进行采样，共享同一个 atlas

@export var enable_compute_by_default: bool = true

# ==================== LOD 纹理 ====================
# 4 级 LOD 纹理，大小分别为 page_table_size 的 1/4, 1/16, 1/64, 1/128
var lod_texture_0: RID  # 1/4
var lod_texture_1: RID  # 1/16
var lod_texture_2: RID  # 1/64
var lod_texture_3: RID  # 1/128

# LOD 级别的 Uniform Sets（用于 compute shader）
var lod_uniform_sets: Array[RID] = []

# LOD 纹理的除数
const LOD_DIVISORS: Array[int] = [4, 16, 64, 128]

# page_table_size 最短边的最小值
const MIN_PAGE_TABLE_SIZE: int = 128

func _init() -> void:
	super._init()
	# 可在这里设置父类导出属性的默认值
	if enable_compute_by_default and compute_shader_path == "":
		compute_shader_path = "res://shaders/compute_sdf.glsl"

func _ready() -> void:
	# 强制限制 page_table_size 最短边 >= 128
	_clamp_page_table_size()
	# 保证矩阵参数同步
	_sync_matrix_params()

# 限制 page_table_size 的最短边至少为 MIN_PAGE_TABLE_SIZE
func _clamp_page_table_size() -> void:
	var min_dim = mini(mini(page_table_size.x, page_table_size.y), page_table_size.z)
	if min_dim < MIN_PAGE_TABLE_SIZE:
		var scale_factor = float(MIN_PAGE_TABLE_SIZE) / float(min_dim)
		page_table_size = Vector3i(
			maxi(MIN_PAGE_TABLE_SIZE, int(page_table_size.x * scale_factor)),
			maxi(MIN_PAGE_TABLE_SIZE, int(page_table_size.y * scale_factor)),
			maxi(MIN_PAGE_TABLE_SIZE, int(page_table_size.z * scale_factor))
		)
		push_warning("RenderScene: page_table_size 最短边已调整为 %d" % MIN_PAGE_TABLE_SIZE)

# 更改 page table 尺寸（运行时可调用，注意需重新初始化资源）
func set_page_table_size(size: Vector3i) -> void:
	page_table_size = size
	_clamp_page_table_size()
	matrix.page_table_size = page_table_size

# 计算 LOD 纹理尺寸（向上取整，最小为 1）
func _calc_lod_size(divisor: int) -> Vector3i:
	return Vector3i(
		maxi(1, (page_table_size.x + divisor - 1) / divisor),
		maxi(1, (page_table_size.y + divisor - 1) / divisor),
		maxi(1, (page_table_size.z + divisor - 1) / divisor)
	)

# 创建单个 LOD 纹理
func _create_lod_texture(size: Vector3i) -> RID:
	var format = RDTextureFormat.new()
	format.format = RenderingDevice.DATA_FORMAT_R32_UINT
	format.width = size.x
	format.height = size.y
	format.depth = size.z
	format.usage_bits = (
		RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT |
		RenderingDevice.TEXTURE_USAGE_STORAGE_BIT |
		RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT |
		RenderingDevice.TEXTURE_USAGE_CAN_COPY_TO_BIT
	)
	format.texture_type = RenderingDevice.TEXTURE_TYPE_3D
	return rd.texture_create(format, RDTextureView.new())

# 创建所有 LOD 纹理
func _create_lod_textures() -> bool:
	if not rd:
		return false
	
	var lod_textures: Array[RID] = []
	for i in range(LOD_DIVISORS.size()):
		var size = _calc_lod_size(LOD_DIVISORS[i])
		var tex = _create_lod_texture(size)
		if not tex.is_valid():
			push_error("RenderScene: Failed to create lod_texture_%d (size: %s)" % [i, size])
			# 清理已创建的纹理
			for t in lod_textures:
				if t.is_valid():
					rd.free_rid(t)
			return false
		lod_textures.append(tex)
	
	lod_texture_0 = lod_textures[0]
	lod_texture_1 = lod_textures[1]
	lod_texture_2 = lod_textures[2]
	lod_texture_3 = lod_textures[3]
	return true

# 为 LOD 纹理创建 Compute Shader Uniform Sets
func _create_lod_uniform_sets() -> bool:
	if not rd or not compute_compiler:
		return false
	
	var shader = compute_compiler.get_shader()
	if not shader.is_valid():
		return false
	
	lod_uniform_sets.clear()
	var lod_textures = get_lod_textures()
	
	for i in range(lod_textures.size()):
		var lod_tex = lod_textures[i]
		if not lod_tex.is_valid():
			push_error("RenderScene: LOD texture %d is invalid" % i)
			_cleanup_lod_uniform_sets()
			return false
		
		# 构建 LOD 级别的 uniforms（用 lod_texture 替换 page_table）
		var uniforms = _build_lod_compute_uniforms(lod_tex)
		var uniform_set = rd.uniform_set_create(uniforms, shader, 0)
		if not uniform_set.is_valid():
			push_error("RenderScene: Failed to create LOD uniform set %d" % i)
			_cleanup_lod_uniform_sets()
			return false
		
		lod_uniform_sets.append(uniform_set)
	
	return true

# 构建 LOD 级别的 Compute Uniforms（使用指定的 page_table 纹理）
func _build_lod_compute_uniforms(lod_page_table: RID) -> Array[RDUniform]:
	var uniforms: Array[RDUniform] = []
	if data_atlas.is_valid() and lod_page_table.is_valid() and sparse_index.is_valid() and allocator_buffer.is_valid():
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 0, [data_atlas]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 1, [lod_page_table]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 2, [allocator_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 3, [bbox_buffer]))
		uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_IMAGE, 4, [sparse_index]))
	return uniforms

# 清理 LOD Uniform Sets
func _cleanup_lod_uniform_sets() -> void:
	if rd:
		for us in lod_uniform_sets:
			if us and us.is_valid():
				rd.free_rid(us)
	lod_uniform_sets.clear()

# 清理 LOD 纹理
func _cleanup_lod_textures() -> void:
	_cleanup_lod_uniform_sets()
	if rd:
		for tex in [lod_texture_0, lod_texture_1, lod_texture_2, lod_texture_3]:
			if tex and tex.is_valid():
				rd.free_rid(tex)
	lod_texture_0 = RID()
	lod_texture_1 = RID()
	lod_texture_2 = RID()
	lod_texture_3 = RID()

# 获取 LOD 纹理数组（便于遍历）
func get_lod_textures() -> Array[RID]:
	return [lod_texture_0, lod_texture_1, lod_texture_2, lod_texture_3]

# 获取指定级别的 LOD 纹理尺寸
func get_lod_size(level: int) -> Vector3i:
	if level < 0 or level >= LOD_DIVISORS.size():
		return Vector3i.ZERO
	return _calc_lod_size(LOD_DIVISORS[level])

# 重写父类 initialize，额外创建 LOD 纹理和 Uniform Sets
func initialize(p_rd: RenderingDevice, fb_format: int) -> bool:
	rd = p_rd
	_clamp_page_table_size()
	
	# 先创建 LOD 纹理
	if not _create_lod_textures():
		return false
	
	# 调用父类初始化（会创建 compute_compiler）
	if not super.initialize(p_rd, fb_format):
		_cleanup_lod_textures()
		return false
	
	# 创建 LOD Uniform Sets（需要在 compute_compiler 创建之后）
	if has_compute_shader:
		if not _create_lod_uniform_sets():
			push_warning("RenderScene: Failed to create LOD uniform sets, LOD compute disabled")
	
	return true

# 重写父类 cleanup，额外清理 LOD 纹理
func cleanup() -> void:
	_cleanup_lod_textures()
	super.cleanup()

# 重写父类 _build_fragment_uniforms，添加 LOD 纹理绑定
func _build_fragment_uniforms() -> Array[RDUniform]:
	var uniforms: Array[RDUniform] = []
	if not (data_atlas.is_valid() and page_table.is_valid() and sparse_index.is_valid() and sampler.is_valid()):
		return uniforms
	
	# 原有绑定 (binding 0-4)
	uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 0, [sampler, data_atlas]))
	uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 1, [sampler, page_table]))
	uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 2, [bbox_buffer]))
	uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER, 3, [matrix_buffer]))
	uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 4, [sampler, sparse_index]))
	
	# LOD 纹理绑定 (binding 5-8)
	var lod_textures = get_lod_textures()
	for i in range(lod_textures.size()):
		var lod_tex = lod_textures[i]
		if lod_tex.is_valid():
			uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 5 + i, [sampler, lod_tex]))
		else:
			# 如果 LOD 纹理无效，绑定主 page_table 作为占位符
			uniforms.append(_create_uniform(RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE, 5 + i, [sampler, page_table]))
	
	return uniforms

# 重写父类 _dispatch_compute，分批处理 page_table 和 LOD 纹理
# 所有 LOD 共享同一个 atlas 和计数器，不重置计数器
func _dispatch_compute(push_constant_data: PackedByteArray) -> void:
	if not compute_compiler:
		return
	
	# 只在开始时重置一次计数器和缓冲区
	rd.buffer_update(allocator_buffer, 0, 4, PackedByteArray([1, 0, 0, 0]))
	rd.buffer_update(bbox_buffer, 0, BBOX_BUFFER_SIZE, _build_bbox_reset_data())
	
	# 清空所有 page_table 纹理（主 page_table 和 LOD 纹理）
	rd.texture_clear(page_table, Color(0, 0, 0, 0), 0, 1, 0, 1)
	rd.texture_clear(sparse_index, Color(0, 0, 0, 0), 0, 1, 0, 1)
	for lod_tex in get_lod_textures():
		if lod_tex.is_valid():
			rd.texture_clear(lod_tex, Color(0, 0, 0, 0), 0, 1, 0, 1)
	
	# 1. 先 dispatch 主 page_table（使用父类的 uniform set，lod_divisor=1）
	# 设置 packed0.w = 1.0 表示主 page_table（divisor=1）
	var main_push_data = _build_lod_push_constants(push_constant_data, page_table_size, 1)
	compute_compiler.dispatch(main_push_data)
	
	# 2. 然后 dispatch 每个 LOD 级别（使用对应的 LOD uniform set）
	for i in range(lod_uniform_sets.size()):
		var lod_size = get_lod_size(i)
		if lod_size == Vector3i.ZERO:
			continue
		
		var lod_uniform_set = lod_uniform_sets[i]
		if not lod_uniform_set.is_valid():
			continue
		
		# 构建 LOD 级别的 push constants（传递 lod_divisor）
		var lod_divisor = LOD_DIVISORS[i]
		var lod_push_data = _build_lod_push_constants(push_constant_data, lod_size, lod_divisor)
		
		# 使用自定义 dispatch（带 LOD uniform set）
		_dispatch_compute_with_uniform_set(lod_uniform_set, lod_size, lod_push_data)
	
	# 添加内存屏障，确保 compute shader 写入完成后再读取
	rd.barrier(RenderingDevice.BARRIER_MASK_ALL_BARRIERS)

# 构建 LOD 级别的 Push Constants
# - 将 lod_divisor 写入 packed0.w（替换 far_plane，compute shader 不需要）
# - 保持 page_table_size 为原始值（用于 SDF 计算）
# - 同时更新 packed1.yzw 为 LOD 纹理实际尺寸（用于边界检查）
func _build_lod_push_constants(base_push_data: PackedByteArray, lod_size: Vector3i, lod_divisor: int) -> PackedByteArray:
	var buffer = base_push_data.duplicate()
	
	# packed0.w (offset 12) = lod_divisor (作为 float 存储)
	var divisor_bytes = PackedFloat32Array([float(lod_divisor)]).to_byte_array()
	for i in range(4):
		buffer[12 + i] = divisor_bytes[i]
	
	# packed1.yzw (offset 20-31) = LOD 纹理实际尺寸（用于边界检查）
	var lod_size_bytes = PackedInt32Array([lod_size.x, lod_size.y, lod_size.z]).to_byte_array()
	for i in range(12):
		buffer[20 + i] = lod_size_bytes[i]
	
	return buffer

# 使用指定的 Uniform Set 执行 Compute Shader
func _dispatch_compute_with_uniform_set(uniform_set: RID, dispatch_size: Vector3i, push_constant_data: PackedByteArray) -> void:
	if not compute_compiler or not rd:
		return
	
	var pipeline = compute_compiler.pipeline
	if not pipeline.is_valid():
		return
	
	var compute_list = rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	
	if uniform_set.is_valid():
		rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
	
	if push_constant_data.size() > 0:
		rd.compute_list_set_push_constant(compute_list, push_constant_data, push_constant_data.size())
	
	rd.compute_list_dispatch(compute_list, dispatch_size.x, dispatch_size.y, dispatch_size.z)
	rd.compute_list_end()

# 触发 SDF 重新计算并执行一次渲染（简易封装）
func regenerate_sdf_and_render(screen_buffer: RID) -> void:
	invalidate_static_sdf()
	render(screen_buffer)
