@tool
class_name Compile_ComputeShader
extends RefCounted
## Compute Shader 编译和执行管理类
## 负责 Compute Shader 的编译、管线创建和 dispatch 执行

# ==================== GPU 资源 ====================

var rd: RenderingDevice
var shader: RID
var pipeline: RID
var uniform_set: RID

var is_initialized: bool = false

# 错误报告控制
var _error_reported: bool = false  # 防止重复报错

# ==================== 配置参数 ====================

## Shader 文件路径
var shader_path: String = ""

## Dispatch 尺寸（默认值，可在 dispatch 时覆盖）
var dispatch_size: Vector3i = Vector3i(1, 1, 1)

# ==================== 初始化 ====================

## 初始化 Compute Shader
## @param p_rd: RenderingDevice 实例
## @param p_shader_path: Shader 文件路径
## @param uniforms: Uniform 绑定数组 [RDUniform, ...]
## @return: 是否成功
func initialize(p_rd: RenderingDevice, p_shader_path: String, uniforms: Array[RDUniform] = []) -> bool:
	rd = p_rd
	shader_path = p_shader_path
	_error_reported = false  # 重置错误报告标志
	
	if not rd:
		push_error("Compile_ComputeShader: RenderingDevice is null")
		return false
	
	if shader_path.is_empty():
		push_error("Compile_ComputeShader: Shader path is empty")
		return false
	
	# 编译 Shader
	if not _compile_shader():
		return false
	
	# 创建计算管线
	pipeline = rd.compute_pipeline_create(shader)
	if not pipeline.is_valid():
		push_error("Compile_ComputeShader: Failed to create compute pipeline")
		return false
	
	# 创建 Uniform Set（如果提供了 uniforms）
	if uniforms.size() > 0:
		uniform_set = rd.uniform_set_create(uniforms, shader, 0)
		if not uniform_set.is_valid():
			push_error("Compile_ComputeShader: Failed to create uniform set")
			return false
	
	is_initialized = true
	return true

## 设置 Uniform Set（初始化后调用）
func set_uniform_set(uniforms: Array[RDUniform]) -> bool:
	if not rd or not shader.is_valid():
		return false
	uniform_set = rd.uniform_set_create(uniforms, shader, 0)
	return uniform_set.is_valid()

# ==================== 执行 ====================

## 执行 Compute Shader（使用默认 dispatch 尺寸）
func dispatch(push_constant_data: PackedByteArray = PackedByteArray()) -> void:
	dispatch_custom(dispatch_size.x, dispatch_size.y, dispatch_size.z, push_constant_data)

## 执行 Compute Shader（自定义 dispatch 尺寸）
func dispatch_custom(x: int, y: int, z: int, push_constant_data: PackedByteArray = PackedByteArray()) -> void:
	if not is_initialized or not rd:
		return
	
	var compute_list = rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	
	if uniform_set.is_valid():
		rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
	
	if push_constant_data.size() > 0:
		rd.compute_list_set_push_constant(compute_list, push_constant_data, push_constant_data.size())
	
	rd.compute_list_dispatch(compute_list, x, y, z)
	rd.compute_list_end()

## 执行 Compute Shader（使用 Vector3i）
func dispatch_vec3i(size: Vector3i, push_constant_data: PackedByteArray = PackedByteArray()) -> void:
	dispatch_custom(size.x, size.y, size.z, push_constant_data)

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
	uniform_set = _free_rid(uniform_set)

## 重置 RID（不释放）
func _reset_rids() -> void:
	shader = RID()
	pipeline = RID()
	uniform_set = RID()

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
		push_error("Compile_ComputeShader: Failed to load shader: " + shader_path)
		return false
	
	var spirv = shader_file.get_spirv()
	
	# 检查编译错误
	var compute_error = spirv.get_stage_compile_error(RenderingDevice.SHADER_STAGE_COMPUTE)
	if not compute_error.is_empty() and not _error_reported:
		_error_reported = true
		var full_error = "Compile_ComputeShader: Compute shader compile error in: " + shader_path + "\n" + compute_error
		push_error(full_error)
		print(full_error)  # 确保控制台显示错误
		#_quit_on_error(full_error)
		return false
	
	shader = rd.shader_create_from_spirv(spirv)
	if not shader.is_valid() and not _error_reported:
		_error_reported = true
		var error_msg = "Compile_ComputeShader: Failed to create shader from: " + shader_path
		push_error(error_msg)
		print(error_msg)  # 确保控制台显示错误
		return false
	
	return true

# ==================== Getter ====================

func get_shader() -> RID:
	return shader
