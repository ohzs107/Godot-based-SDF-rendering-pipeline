@tool
class_name Matrix
extends RefCounted
## 矩阵计算工具类
## 对应 shaders/include/transform.glsl 的 GDScript 实现
## 提供相机空间、世界空间、屏幕空间的各种矩阵变换

# ==================== 相机参数 ====================

## 相机位置
var camera_pos: Vector3 = Vector3.ZERO
## 相机前向方向
var camera_forward: Vector3 = Vector3.FORWARD
## 相机上向量
var camera_up: Vector3 = Vector3.UP
## 垂直视场角（弧度）
var fov: float = deg_to_rad(70.0)
## 屏幕宽高比
var aspect: float = 16.0 / 9.0
## 近裁剪面
var near_plane: float = 0.1
## 远裁剪面
var far_plane: float = 1000.0

# ==================== 渲染参数 ====================

## 当前时间（用于动画）
var time: float = 0.0
## Data Atlas 纹理大小
var atlas_size: int = 128
## Block 大小（每个 block 存储的邻域数据）
var block_size: int = 4
## 视口尺寸（像素）
var viewport_size: Vector2i = Vector2i(1920, 1080)

# ==================== 物体变换参数 ====================

## 物体世界位置（立方体中心）
var world_pos: Vector3 = Vector3.ZERO
## 物体旋转（欧拉角，弧度）
var world_rot: Vector3 = Vector3.ZERO
## 物体缩放
var world_scl: Vector3 = Vector3.ONE
## page_table 尺寸（支持非立方体，各轴独立设置）
var page_table_size: Vector3i = Vector3i(64, 64, 64)

# ==================== LOD 参数 ====================

## LOD 距离阈值（世界空间距离）
## x=LOD0, y=LOD1, z=LOD2, w=LOD3
var lod_distances: Vector4 = Vector4(5.0, 10.0, 20.0, 40.0)

# ==================== 构造函数 ====================

func _init() -> void:
	pass

## 从 Godot Camera3D 设置相机参数
func set_camera_from_camera3d(camera: Camera3D) -> void:
	if not camera:
		return
	camera_pos = camera.global_position
	camera_forward = -camera.global_transform.basis.z
	camera_up = camera.global_transform.basis.y
	fov = deg_to_rad(camera.fov)
	# aspect 需要从 viewport 获取
	var viewport = camera.get_viewport()
	if viewport:
		var size = viewport.get_visible_rect().size
		if size.y > 0:
			aspect = size.x / size.y

## 直接从相机的 Transform 设置相机参数（更精确的方法）
## 这确保了 Matrix 类与相机控制器完全一致
func set_camera_from_transform(camera_transform: Transform3D, p_fov: float, p_aspect: float) -> void:
	camera_pos = camera_transform.origin
	camera_forward = -camera_transform.basis.z  # Godot 相机朝向 -Z
	camera_up = camera_transform.basis.y
	fov = p_fov
	aspect = p_aspect

## 从 Transform3D 设置物体变换参数
func set_world_transform(transform: Transform3D) -> void:
	world_pos = transform.origin
	world_rot = transform.basis.get_euler()
	world_scl = transform.basis.get_scale()

## 设置物体变换参数（分别设置）
func set_world_params(pos: Vector3, rot: Vector3, scl: Vector3, pt_size: Vector3i = Vector3i(64, 64, 64)) -> void:
	world_pos = pos
	world_rot = rot
	world_scl = scl
	page_table_size = pt_size

## 设置视口尺寸
func set_viewport_size(size: Vector2i) -> void:
	viewport_size = size

## 获取视口尺寸
func get_viewport_size() -> Vector2i:
	return viewport_size

# ==================== 欧拉角旋转矩阵 ====================

## 从欧拉角构建旋转矩阵 (对应 GLSL: euler_to_rotation_matrix)
## R = Rz * Ry * Rx
## 
## GLSL mat3(a,b,c, d,e,f, g,h,i) 按列填充：
##   列0 = (a, b, c), 列1 = (d, e, f), 列2 = (g, h, i)
## 即 mat3[col][row]，列主序存储
##
## Godot Basis(x, y, z) 中 x, y, z 是行向量：
##   行0 = x, 行1 = y, 行2 = z
## 访问方式 basis[row][col] 或 basis.x/y/z[col]
##
## 因此需要转置：GLSL 的列变成 Godot 的行
func euler_to_rotation_matrix(euler: Vector3) -> Basis:
	var cx = cos(euler.x)
	var sx = sin(euler.x)
	var cy = cos(euler.y)
	var sy = sin(euler.y)
	var cz = cos(euler.z)
	var sz = sin(euler.z)
	
	# GLSL 列主序矩阵：
	#   列0 = (cy*cz, cy*sz, -sy)
	#   列1 = (sx*sy*cz - cx*sz, sx*sy*sz + cx*cz, sx*cy)
	#   列2 = (cx*sy*cz + sx*sz, cx*sy*sz - sx*cz, cx*cy)
	#
	# 转置后变成 Godot 行主序：
	#   行0 = (cy*cz, sx*sy*cz - cx*sz, cx*sy*cz + sx*sz)
	#   行1 = (cy*sz, sx*sy*sz + cx*cz, cx*sy*sz - sx*cz)
	#   行2 = (-sy, sx*cy, cx*cy)
	return Basis(
		Vector3(cy * cz, sx * sy * cz - cx * sz, cx * sy * cz + sx * sz),  # 行0
		Vector3(cy * sz, sx * sy * sz + cx * cz, cx * sy * sz - sx * cz),  # 行1
		Vector3(-sy, sx * cy, cx * cy)                                      # 行2
	)

## 获取归一化空间中心点 (对应 GLSL: get_normalized_center)
func get_normalized_center() -> Vector3:
	return Vector3(0.5, 0.5, 0.5)

# ==================== 相机空间相关矩阵 ====================

## 相机到世界的旋转矩阵 (对应 GLSL: get_camera_to_world_rotation)
## 将相机空间方向转换到世界空间
## 重要：这个函数构建的矩阵必须与 camera_controller.gd 中的旋转行为一致
func create_camera_to_world_matrix() -> Basis:
	# 直接使用相机的基向量，避免计算误差
	# camera_forward 是相机看向的方向（-Z 方向旋转后）
	# camera_up 是相机的上方向（Y 方向旋转后）
	var forward = camera_forward.normalized()
	var up = camera_up.normalized()
	
	# 计算 right 向量：forward 叉乘 up
	var right = forward.cross(up).normalized()
	
	# 方向映射：
	# right: 正向（修复AD和鼠标左右相反问题）
	# up: 正向
	# forward: 负向（相机看向 -Z）
	return Basis(right, up, -forward)

## 世界到相机的旋转矩阵 (对应 GLSL: create_world_to_camera_rotation_matrix)
## 仅方向变换，不含位置
func create_world_to_camera_rotation_matrix() -> Basis:
	return create_camera_to_world_matrix().transposed()

## 完整的世界到相机空间变换矩阵 (对应 GLSL: get_world_to_camera_matrix)
## 包含位置和方向变换
func create_world_to_camera_matrix() -> Transform3D:
	# 使用旋转矩阵的转置（保持与 create_camera_to_world_matrix 的一致性）
	var rot = create_world_to_camera_rotation_matrix()
	
	# 平移部分: -rot * camera_pos
	var origin = -(rot * camera_pos)
	return Transform3D(rot, origin)

## 完整的相机到世界空间变换矩阵 (对应 GLSL: get_camera_to_world_matrix)
## create_world_to_camera_matrix 的逆矩阵
## 使用与 create_camera_to_world_matrix() 一致的行构造方式
func create_camera_to_world_matrix_full() -> Transform3D:
	var rot = create_camera_to_world_matrix()
	return Transform3D(rot, camera_pos)

# ==================== 射线方向计算 ====================

## 获取相机空间射线方向 (对应 GLSL: get_ray_direction)
## uv: 屏幕坐标 [0, 1]
func get_ray_direction(uv: Vector2) -> Vector3:
	var ndc = uv * 2.0 - Vector2.ONE
	ndc.x *= aspect
	var tan_half_fov = tan(fov * 0.5)
	return Vector3(ndc.x * tan_half_fov, ndc.y * tan_half_fov, 1.0).normalized()

## 获取世界空间射线方向
func get_world_ray_direction(uv: Vector2) -> Vector3:
	var local_dir = get_ray_direction(uv)
	return create_camera_to_world_matrix() * local_dir

# ==================== 空间坐标转换 ====================

## 世界空间到屏幕空间 (对应 GLSL: world_to_screen)
## 返回 NDC 坐标 [-1, 1]
func world_to_screen(pos_world: Vector3) -> Vector3:
	var view_matrix = create_world_to_camera_matrix()
	var view_pos = view_matrix * pos_world
	
	var tan_half_fov = tan(fov * 0.5)
	var clip_pos = Vector3.ZERO
	var abs_z = abs(view_pos.z)
	if abs_z > 0.0001:
		clip_pos.x = view_pos.x / (tan_half_fov * aspect) / abs_z
		clip_pos.y = view_pos.y / tan_half_fov / abs_z
		clip_pos.z = (view_pos.z * (far_plane + near_plane) - 2.0 * far_plane * near_plane) / (far_plane - near_plane) / abs_z
	return clip_pos

## 屏幕空间到世界空间 (对应 GLSL: screen_to_world)
## screen_pos: NDC 坐标 [-1, 1]
## depth: 线性深度值
func screen_to_world(screen_pos: Vector2, depth: float) -> Vector3:
	var tan_half_fov = tan(fov * 0.5)
	var view_pos = Vector3(
		screen_pos.x * tan_half_fov * aspect * depth,
		screen_pos.y * tan_half_fov * depth,
		-depth
	)
	var camera_to_world = create_camera_to_world_matrix_full()
	return camera_to_world * view_pos

# ==================== 核心变换函数 ====================

## 将世界空间射线变换到局部空间 (对应 GLSL: transform_ray_to_local)
## 返回变换后的 [ray_origin, ray_dir]
func transform_ray_to_local(ray_origin: Vector3, ray_dir: Vector3) -> Array:
	var inv_rot = euler_to_rotation_matrix(world_rot).transposed()
	var size = Vector3(page_table_size)
	
	# 逆变换：平移 -> 旋转 -> 缩放 -> 归一化空间转回 page_table 空间
	var p = inv_rot * (ray_origin - world_pos) / world_scl
	var new_dir = (inv_rot * ray_dir / world_scl).normalized()
	var new_origin = (p + Vector3(0.5, 0.5, 0.5)) * size
	
	return [new_origin, new_dir]

## 将局部位置变换到世界空间 (对应 GLSL: transform_position_to_world)
func transform_position_to_world(local_pos: Vector3) -> Vector3:
	var rot = euler_to_rotation_matrix(world_rot)
	var p = local_pos / Vector3(page_table_size) - Vector3(0.5, 0.5, 0.5)
	return world_pos + rot * (p * world_scl)

## 将局部法线变换到世界空间 (对应 GLSL: transform_normal_to_world)
## 处理非均匀缩放
func transform_normal_to_world(local_normal: Vector3) -> Vector3:
	var rot = euler_to_rotation_matrix(world_rot)
	return (rot * (local_normal / world_scl)).normalized()

## 将世界位置变换到局部空间
func transform_position_to_local(world_position: Vector3) -> Vector3:
	var inv_rot = euler_to_rotation_matrix(world_rot).transposed()
	var p = inv_rot * (world_position - world_pos) / world_scl
	return (p + Vector3(0.5, 0.5, 0.5)) * Vector3(page_table_size)

# ==================== 投影矩阵 ====================

## 创建透视投影矩阵
func create_perspective_matrix() -> Projection:
	return Projection.create_perspective(rad_to_deg(fov), aspect, near_plane, far_plane)

## 创建正交投影矩阵
func create_orthographic_matrix(size: float) -> Projection:
	return Projection.create_orthogonal(-size * aspect, size * aspect, -size, size, near_plane, far_plane)

# ==================== 用于 Push Constants 的数据构建 ====================

## 构建相机 Push Constants 数据 (对应 uniforms.glsl 中的 Camera 结构体)
## 视口尺寸存储在 w 分量中：pos.w = viewport_width, forward.w = viewport_height
func build_camera_push_constants() -> PackedByteArray:
	var buffer = PackedByteArray()
	# cam_pos: vec4 (16 bytes) - w = viewport_width
	buffer.append_array(PackedFloat32Array([camera_pos.x, camera_pos.y, camera_pos.z, float(viewport_size.x)]).to_byte_array())
	# cam_forward: vec4 (16 bytes) - w = viewport_height
	buffer.append_array(PackedFloat32Array([camera_forward.x, camera_forward.y, camera_forward.z, float(viewport_size.y)]).to_byte_array())
	# cam_up: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([camera_up.x, camera_up.y, camera_up.z, 0.0]).to_byte_array())
	return buffer

## 构建世界变换 Push Constants 数据 (对应 uniforms.glsl 中的 WorldTransform 结构体)
func build_world_transform_push_constants() -> PackedByteArray:
	var buffer = PackedByteArray()
	# world_pos: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_pos.x, world_pos.y, world_pos.z, 0.0]).to_byte_array())
	# world_rot: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_rot.x, world_rot.y, world_rot.z, 0.0]).to_byte_array())
	# world_scl: vec4 (16 bytes)
	buffer.append_array(PackedFloat32Array([world_scl.x, world_scl.y, world_scl.z, 0.0]).to_byte_array())
	return buffer

## 构建矩阵相关的 Push Constants 数据 (Camera + WorldTransform)
## 输出 96 bytes: Camera struct (48 bytes) + WorldTransform struct (48 bytes)
func build_matrix_push_constants() -> PackedByteArray:
	var buffer = PackedByteArray()
	# Camera struct (48 bytes)
	buffer.append_array(build_camera_push_constants())
	# WorldTransform struct (48 bytes)
	buffer.append_array(build_world_transform_push_constants())
	return buffer

## 将 float 转换为 uint bits（用于在 uvec4 中存储 float）
func _float_to_uint_bits(value: float) -> int:
	var bytes = PackedFloat32Array([value]).to_byte_array()
	return bytes.decode_u32(0)

# ==================== 静态工具函数 ====================

## 角度转弧度
static func deg_to_rad_static(degrees: float) -> float:
	return degrees * PI / 180.0

## 弧度转角度
static func rad_to_deg_static(radians: float) -> float:
	return radians * 180.0 / PI

## 打印矩阵（调试用）
static func print_basis(basis: Basis, name: String = "Basis") -> void:
	print(name + ":")
	print("  X: ", basis.x)
	print("  Y: ", basis.y)
	print("  Z: ", basis.z)

## 打印变换（调试用）
static func print_transform(transform: Transform3D, name: String = "Transform") -> void:
	print(name + ":")
	print("  Basis X: ", transform.basis.x)
	print("  Basis Y: ", transform.basis.y)
	print("  Basis Z: ", transform.basis.z)
	print("  Origin: ", transform.origin)

# ==================== Matrix Buffer 数据构建 ====================

## Matrix Buffer 大小常量（400 bytes）
const MATRIX_BUFFER_SIZE = 400

## 构建 Matrix Buffer 数据（供 GPU 使用）
## 布局（std430，列主序）：
##   camera_to_world_rot:   mat3 as 3x vec4 (48 bytes)
##   world_to_camera_rot:   mat3 as 3x vec4 (48 bytes)
##   world_to_camera:       mat4 as 4x vec4 (64 bytes)
##   camera_to_world:       mat4 as 4x vec4 (64 bytes)
##   world_rotation:        mat3 as 3x vec4 (48 bytes)
##   world_rotation_inv:    mat3 as 3x vec4 (48 bytes)
##   perspective_proj:      mat4 as 4x vec4 (64 bytes)
##   lod_distances:         vec4 (16 bytes)
## 总计: 400 bytes
func build_matrix_buffer() -> PackedByteArray:
	var buffer = PackedByteArray()
	
	# 1. camera_to_world_rot (mat3 -> 3x vec4, 48 bytes)
	var cam_to_world_rot = create_camera_to_world_matrix()
	buffer.append_array(_pack_mat3_as_vec4s(cam_to_world_rot))
	
	# 2. world_to_camera_rot (mat3 -> 3x vec4, 48 bytes)
	var world_to_cam_rot = create_world_to_camera_rotation_matrix()
	buffer.append_array(_pack_mat3_as_vec4s(world_to_cam_rot))
	
	# 3. world_to_camera (mat4 -> 4x vec4, 64 bytes)
	var world_to_cam = create_world_to_camera_matrix()
	buffer.append_array(_pack_transform_as_mat4(world_to_cam))
	
	# 4. camera_to_world (mat4 -> 4x vec4, 64 bytes)
	var cam_to_world = create_camera_to_world_matrix_full()
	buffer.append_array(_pack_transform_as_mat4(cam_to_world))
	
	# 5. world_rotation (mat3 -> 3x vec4, 48 bytes)
	var world_rot_mat = euler_to_rotation_matrix(world_rot)
	buffer.append_array(_pack_mat3_as_vec4s(world_rot_mat))
	
	# 6. world_rotation_inv (mat3 -> 3x vec4, 48 bytes)
	var world_rot_inv = world_rot_mat.transposed()
	buffer.append_array(_pack_mat3_as_vec4s(world_rot_inv))
	
	# 7. perspective_proj (mat4 -> 4x vec4, 64 bytes)
	var proj = create_perspective_matrix()
	buffer.append_array(_pack_projection_as_mat4(proj))
	
	# 8. lod_distances (vec4, 16 bytes)
	buffer.append_array(PackedFloat32Array([lod_distances.x, lod_distances.y, lod_distances.z, lod_distances.w]).to_byte_array())
	
	return buffer

## 将 Basis (mat3) 打包为 3 个 vec4（std430 布局，列主序）
## 每列占 16 bytes (vec4)，xyz 存数据，w 为 padding
func _pack_mat3_as_vec4s(basis: Basis) -> PackedByteArray:
	var data = PackedByteArray()
	# 列 0 (basis.x)
	data.append_array(PackedFloat32Array([basis.x.x, basis.x.y, basis.x.z, 0.0]).to_byte_array())
	# 列 1 (basis.y)
	data.append_array(PackedFloat32Array([basis.y.x, basis.y.y, basis.y.z, 0.0]).to_byte_array())
	# 列 2 (basis.z)
	data.append_array(PackedFloat32Array([basis.z.x, basis.z.y, basis.z.z, 0.0]).to_byte_array())
	return data

## 将 Transform3D 打包为 mat4（std430 布局，列主序）
## 4 个 vec4，共 64 bytes
func _pack_transform_as_mat4(transform: Transform3D) -> PackedByteArray:
	var data = PackedByteArray()
	var b = transform.basis
	var o = transform.origin
	# 列 0
	data.append_array(PackedFloat32Array([b.x.x, b.x.y, b.x.z, 0.0]).to_byte_array())
	# 列 1
	data.append_array(PackedFloat32Array([b.y.x, b.y.y, b.y.z, 0.0]).to_byte_array())
	# 列 2
	data.append_array(PackedFloat32Array([b.z.x, b.z.y, b.z.z, 0.0]).to_byte_array())
	# 列 3 (平移)
	data.append_array(PackedFloat32Array([o.x, o.y, o.z, 1.0]).to_byte_array())
	return data

## 将 Projection 打包为 mat4（std430 布局，列主序）
## Godot 的 Projection 是行主序，需要转置
func _pack_projection_as_mat4(proj: Projection) -> PackedByteArray:
	var data = PackedByteArray()
	# Projection 存储为 4 个 Vector4（行），需要转置为列
	# 列 0: [proj[0].x, proj[1].x, proj[2].x, proj[3].x]
	data.append_array(PackedFloat32Array([proj[0].x, proj[1].x, proj[2].x, proj[3].x]).to_byte_array())
	# 列 1: [proj[0].y, proj[1].y, proj[2].y, proj[3].y]
	data.append_array(PackedFloat32Array([proj[0].y, proj[1].y, proj[2].y, proj[3].y]).to_byte_array())
	# 列 2: [proj[0].z, proj[1].z, proj[2].z, proj[3].z]
	data.append_array(PackedFloat32Array([proj[0].z, proj[1].z, proj[2].z, proj[3].z]).to_byte_array())
	# 列 3: [proj[0].w, proj[1].w, proj[2].w, proj[3].w]
	data.append_array(PackedFloat32Array([proj[0].w, proj[1].w, proj[2].w, proj[3].w]).to_byte_array())
	return data
