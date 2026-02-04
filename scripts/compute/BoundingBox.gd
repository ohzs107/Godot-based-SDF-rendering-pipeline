@tool
class_name BoundingBox
extends RefCounted
## 包围盒工具类
## 提供包围盒角点生成、视锥裁剪检测、立方体顶点生成等功能

# ==================== 包围盒数据结构 ====================

## 包围盒最小点（局部空间）
var bb_min: Vector3 = Vector3.ZERO
## 包围盒最大点（局部空间）
var bb_max: Vector3 = Vector3.ONE

# ==================== 构造函数 ====================

func _init(p_min: Vector3 = Vector3.ZERO, p_max: Vector3 = Vector3.ONE) -> void:
	bb_min = p_min
	bb_max = p_max

## 从 page_table_size 创建包围盒（局部空间 [0, size]）
## 支持 Vector3i（非立方体尺寸）和 int（立方体尺寸）
static func from_page_table_size(size) -> BoundingBox:
	if size is Vector3i:
		return BoundingBox.new(Vector3.ZERO, Vector3(size))
	elif size is int:
		return BoundingBox.new(Vector3.ZERO, Vector3(size, size, size))
	else:
		push_error("BoundingBox.from_page_table_size(): Invalid size type, expected Vector3i or int")
		return BoundingBox.new(Vector3.ZERO, Vector3.ONE)

## 从两个点创建包围盒
static func from_points(p_min: Vector3, p_max: Vector3) -> BoundingBox:
	return BoundingBox.new(p_min, p_max)

# ==================== 角点生成 ====================

## 获取包围盒的 8 个角点（局部空间）
func get_corners() -> PackedVector3Array:
	var corners = PackedVector3Array()
	corners.append(Vector3(bb_min.x, bb_min.y, bb_min.z))  # 0: 左下后
	corners.append(Vector3(bb_max.x, bb_min.y, bb_min.z))  # 1: 右下后
	corners.append(Vector3(bb_max.x, bb_max.y, bb_min.z))  # 2: 右上后
	corners.append(Vector3(bb_min.x, bb_max.y, bb_min.z))  # 3: 左上后
	corners.append(Vector3(bb_min.x, bb_min.y, bb_max.z))  # 4: 左下前
	corners.append(Vector3(bb_max.x, bb_min.y, bb_max.z))  # 5: 右下前
	corners.append(Vector3(bb_max.x, bb_max.y, bb_max.z))  # 6: 右上前
	corners.append(Vector3(bb_min.x, bb_max.y, bb_max.z))  # 7: 左上前
	return corners

## 获取包围盒中心点（局部空间）
func get_center() -> Vector3:
	return (bb_min + bb_max) * 0.5

## 获取包围盒尺寸
func get_size() -> Vector3:
	return bb_max - bb_min

# ==================== 视锥裁剪 ====================

## 检测包围盒是否在视锥内（使用 Matrix 进行变换）
## matrix: 已配置好相机和物体变换参数的 Matrix 实例
## cam_pos: 相机世界位置
## max_distance: 最大渲染距离
## 返回: 是否可见
func is_visible_in_frustum(matrix: Matrix, cam_pos: Vector3, max_distance: float = 1000.0) -> bool:
	var corners = get_corners()
	var screen_points: Array[Vector3] = []
	var any_in_front = false
	
	# 获取视图矩阵（只计算一次）
	var view_matrix = matrix.create_world_to_camera_matrix()
	
	for corner in corners:
		var world_pos = matrix.transform_position_to_world(corner)
		
		# 检测距离
		var distance = (world_pos - cam_pos).length()
		if distance > max_distance:
			continue
		
		# 转换到屏幕空间
		var screen_pos = matrix.world_to_screen(world_pos)
		screen_points.append(screen_pos)
		
		# 检测是否在相机前方（z < 0 在相机空间表示在相机前方）
		var view_pos = view_matrix * world_pos
		if view_pos.z < 0:
			any_in_front = true
	
	# 如果没有任何角点在相机前方，不渲染
	if not any_in_front:
		return false
	
	# 如果没有有效的屏幕点，不渲染
	if screen_points.is_empty():
		return false
	
	# 计算屏幕空间 AABB
	var screen_min = Vector2(INF, INF)
	var screen_max = Vector2(-INF, -INF)
	
	for sp in screen_points:
		screen_min.x = min(screen_min.x, sp.x)
		screen_min.y = min(screen_min.y, sp.y)
		screen_max.x = max(screen_max.x, sp.x)
		screen_max.y = max(screen_max.y, sp.y)
	
	# 检测屏幕空间 AABB 是否与视口相交（NDC 范围 [-1, 1]）
	if screen_max.x < -1.0 or screen_min.x > 1.0:
		return false
	if screen_max.y < -1.0 or screen_min.y > 1.0:
		return false
	
	return true

## 获取视锥裁剪的详细信息（用于调试）
## 返回: { visible: bool, screen_min: Vector2, screen_max: Vector2, corners_in_front: int }
func get_frustum_cull_info(matrix: Matrix, cam_pos: Vector3, max_distance: float = 1000.0) -> Dictionary:
	var corners = get_corners()
	var screen_points: Array[Vector3] = []
	var corners_in_front = 0
	
	var view_matrix = matrix.create_world_to_camera_matrix()
	
	for corner in corners:
		var world_pos = matrix.transform_position_to_world(corner)
		var distance = (world_pos - cam_pos).length()
		
		if distance > max_distance:
			continue
		
		var screen_pos = matrix.world_to_screen(world_pos)
		screen_points.append(screen_pos)
		
		var view_pos = view_matrix * world_pos
		if view_pos.z < 0:
			corners_in_front += 1
	
	var screen_min = Vector2(INF, INF)
	var screen_max = Vector2(-INF, -INF)
	
	for sp in screen_points:
		screen_min.x = min(screen_min.x, sp.x)
		screen_min.y = min(screen_min.y, sp.y)
		screen_max.x = max(screen_max.x, sp.x)
		screen_max.y = max(screen_max.y, sp.y)
	
	var visible = corners_in_front > 0 and not screen_points.is_empty()
	if visible:
		visible = not (screen_max.x < -1.0 or screen_min.x > 1.0 or screen_max.y < -1.0 or screen_min.y > 1.0)
	
	return {
		"visible": visible,
		"screen_min": screen_min,
		"screen_max": screen_max,
		"corners_in_front": corners_in_front
	}

# ==================== 立方体顶点生成 ====================

## 生成立方体的三角形顶点（36 个顶点，12 个三角形）
## 顶点为局部空间坐标，可直接传递给顶点着色器进行 GPU 端变换
func generate_cube_vertices() -> PackedVector3Array:
	var vertices = PackedVector3Array()
	var corners = get_corners()
	
	# 6 个面，每面 2 个三角形（逆时针顺序为正面）
	# 前面 (z+)
	vertices.append(corners[4]); vertices.append(corners[5]); vertices.append(corners[6])
	vertices.append(corners[4]); vertices.append(corners[6]); vertices.append(corners[7])
	# 后面 (z-)
	vertices.append(corners[1]); vertices.append(corners[0]); vertices.append(corners[3])
	vertices.append(corners[1]); vertices.append(corners[3]); vertices.append(corners[2])
	# 右面 (x+)
	vertices.append(corners[5]); vertices.append(corners[1]); vertices.append(corners[2])
	vertices.append(corners[5]); vertices.append(corners[2]); vertices.append(corners[6])
	# 左面 (x-)
	vertices.append(corners[0]); vertices.append(corners[4]); vertices.append(corners[7])
	vertices.append(corners[0]); vertices.append(corners[7]); vertices.append(corners[3])
	# 上面 (y+)
	vertices.append(corners[3]); vertices.append(corners[7]); vertices.append(corners[6])
	vertices.append(corners[3]); vertices.append(corners[6]); vertices.append(corners[2])
	# 下面 (y-)
	vertices.append(corners[0]); vertices.append(corners[1]); vertices.append(corners[5])
	vertices.append(corners[0]); vertices.append(corners[5]); vertices.append(corners[4])
	
	return vertices

## 生成线框立方体的线段顶点（24 个顶点，12 条线段）
func generate_wireframe_vertices() -> PackedVector3Array:
	var vertices = PackedVector3Array()
	var corners = get_corners()
	
	# 12 条边
	# 底面 4 条边
	vertices.append(corners[0]); vertices.append(corners[1])
	vertices.append(corners[1]); vertices.append(corners[5])
	vertices.append(corners[5]); vertices.append(corners[4])
	vertices.append(corners[4]); vertices.append(corners[0])
	# 顶面 4 条边
	vertices.append(corners[3]); vertices.append(corners[2])
	vertices.append(corners[2]); vertices.append(corners[6])
	vertices.append(corners[6]); vertices.append(corners[7])
	vertices.append(corners[7]); vertices.append(corners[3])
	# 垂直 4 条边
	vertices.append(corners[0]); vertices.append(corners[3])
	vertices.append(corners[1]); vertices.append(corners[2])
	vertices.append(corners[5]); vertices.append(corners[6])
	vertices.append(corners[4]); vertices.append(corners[7])
	
	return vertices

# ==================== 包围盒操作 ====================

## 扩展包围盒（添加边距）
func expand(margin: float) -> BoundingBox:
	return BoundingBox.new(
		bb_min - Vector3(margin, margin, margin),
		bb_max + Vector3(margin, margin, margin)
	)

## 合并两个包围盒
func merge(other: BoundingBox) -> BoundingBox:
	return BoundingBox.new(
		Vector3(min(bb_min.x, other.bb_min.x), min(bb_min.y, other.bb_min.y), min(bb_min.z, other.bb_min.z)),
		Vector3(max(bb_max.x, other.bb_max.x), max(bb_max.y, other.bb_max.y), max(bb_max.z, other.bb_max.z))
	)

## 检测点是否在包围盒内
func contains_point(point: Vector3) -> bool:
	return point.x >= bb_min.x and point.x <= bb_max.x \
		and point.y >= bb_min.y and point.y <= bb_max.y \
		and point.z >= bb_min.z and point.z <= bb_max.z

## 检测两个包围盒是否相交
func intersects(other: BoundingBox) -> bool:
	return bb_min.x <= other.bb_max.x and bb_max.x >= other.bb_min.x \
		and bb_min.y <= other.bb_max.y and bb_max.y >= other.bb_min.y \
		and bb_min.z <= other.bb_max.z and bb_max.z >= other.bb_min.z

## 检测包围盒是否有效（max > min）
func is_valid() -> bool:
	return bb_max.x > bb_min.x and bb_max.y > bb_min.y and bb_max.z > bb_min.z

# ==================== 静态工具函数 ====================

## 从 GPU bbox_buffer 数据解析包围盒
## bbox_data: 从 GPU 读取的包围盒缓冲区数据
## index: 包围盒索引（0 为第一个）
## 返回: BoundingBox 实例，如果数据无效返回 null
## 新格式 (48 字节/单元): min(16) + max(16) + transform(16)
static func from_gpu_buffer(bbox_data: PackedByteArray, index: int = 0) -> BoundingBox:
	# 缓冲区布局：16 字节头（计数器 + padding）+ 每个包围盒 48 字节
	# min: (x, y, z, scale.x)
	# max: (x, y, z, scale.y)
	# transform: (offset.x, offset.y, offset.z, scale.z)
	var header_size = 16
	var bbox_size = 48
	var offset = header_size + index * bbox_size
	
	if bbox_data.size() < offset + bbox_size:
		return null
	
	var bb_min_arr = bbox_data.slice(offset, offset + 16).to_int32_array()
	var bb_max_arr = bbox_data.slice(offset + 16, offset + 32).to_int32_array()
	# transform_arr 用于需要时扩展
	# var transform_arr = bbox_data.slice(offset + 32, offset + 48).to_int32_array()
	
	if bb_min_arr.size() < 4 or bb_max_arr.size() < 4:
		return null
	
	var p_min = Vector3(float(bb_min_arr[0]), float(bb_min_arr[1]), float(bb_min_arr[2]))
	var p_max = Vector3(float(bb_max_arr[0]), float(bb_max_arr[1]), float(bb_max_arr[2]))
	
	var bbox = BoundingBox.new(p_min, p_max)
	if not bbox.is_valid():
		return null
	
	return bbox

## 从 GPU bbox_buffer 数据解析包围盒计数
static func get_bbox_count_from_buffer(bbox_data: PackedByteArray) -> int:
	if bbox_data.size() < 4:
		return 0
	var count_arr = bbox_data.slice(0, 4).to_int32_array()
	if count_arr.size() == 0:
		return 0
	return count_arr[0]

# ==================== 调试输出 ====================

func _to_string() -> String:
	return "BoundingBox(min=%s, max=%s, size=%s)" % [bb_min, bb_max, get_size()]
