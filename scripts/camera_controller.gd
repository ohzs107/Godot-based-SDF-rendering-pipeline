extends Node
# 相机引用
@onready var camera: Camera3D = get_parent()

# 鼠标灵敏度
@export var mouse_sensitivity: float = 0.003

# 移动速度
@export var move_speed: float = 5.0

# 内部角度状态（弧度）
var _yaw: float = 0.0    # 绕世界 Y 轴旋转（左右看）
var _pitch: float = 0.0  # 绕局部 X 轴旋转（上下看）

# 调试计时器
var _debug_timer: float = 0.0

func _ready() -> void:
	# 捕获鼠标
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	# 从相机初始朝向提取角度
	if camera:
		_extract_angles_from_camera()

func _input(event: InputEvent) -> void:
	# ESC 键释放/捕获鼠标
	if event is InputEventKey and event.pressed:
		match event.keycode:
			KEY_ESCAPE:
				var new_mode = Input.MOUSE_MODE_VISIBLE if Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED else Input.MOUSE_MODE_CAPTURED
				Input.set_mouse_mode(new_mode)
			KEY_Q:
				get_tree().quit()
	
	# 鼠标移动（FPS 旋转）
	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		if not Input.is_key_pressed(KEY_ALT):
			_yaw += event.relative.x * mouse_sensitivity
			_pitch -= event.relative.y * mouse_sensitivity
			_pitch = clamp(_pitch, -PI * 0.47, PI * 0.47)
			_update_camera_rotation()

func _process(delta: float) -> void:
	if not camera or Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		return
	
	# 调试：每秒打印相机信息
	_debug_timer += delta
	if _debug_timer >= 1.0:
		_debug_timer = 0.0
		#_print_camera_debug_info()
	
	# WASD 移动
	var input_dir = _get_movement_input()
	if input_dir.length() > 0:
		input_dir = input_dir.normalized()
		var move_basis = Basis(Vector3.UP, _yaw)
		var world_dir = move_basis * input_dir
		camera.global_position += world_dir * move_speed * delta

## 获取移动输入方向（WASD + Space/Shift）
func _get_movement_input() -> Vector3:
	var input_dir = Vector3.ZERO
	if Input.is_key_pressed(KEY_W):
		input_dir.z -= 1  # 前
	if Input.is_key_pressed(KEY_S):
		input_dir.z += 1  # 后
	if Input.is_key_pressed(KEY_A):
		input_dir.x += 1  # 左
	if Input.is_key_pressed(KEY_D):
		input_dir.x -= 1  # 右
	if Input.is_key_pressed(KEY_SPACE):
		input_dir.y += 1  # 上
	if Input.is_key_pressed(KEY_SHIFT):
		input_dir.y -= 1  # 下
	return input_dir

## 打印调试信息
func _print_camera_debug_info() -> void:
	var cam_pos = camera.global_position
	var cam_forward = -camera.global_transform.basis.z
	var cam_up = camera.global_transform.basis.y
	var cam_right = camera.global_transform.basis.x
	print("=== 相机信息 ===")
	print("位置: ", cam_pos)
	print("前向: ", cam_forward)
	print("上向: ", cam_up)
	print("右向: ", cam_right)
	print("Yaw: ", rad_to_deg(_yaw), "°")
	print("Pitch: ", rad_to_deg(_pitch), "°")
	print("===============")

## 从相机当前朝向提取 yaw 和 pitch 角度
func _extract_angles_from_camera() -> void:
	if not camera:
		return
	var forward = -camera.global_transform.basis.z
	_yaw = atan2(forward.x, forward.z)
	var horizontal_length = sqrt(forward.x * forward.x + forward.z * forward.z)
	_pitch = atan2(forward.y, horizontal_length)

## 使用向量直接构建 FPS 相机旋转（避免万向节锁）
func _update_camera_rotation() -> void:
	if not camera:
		return
	
	# 预计算三角函数值（避免重复计算）
	var cos_pitch = cos(_pitch)
	var sin_pitch = sin(_pitch)
	var cos_yaw = cos(_yaw)
	var sin_yaw = sin(_yaw)
	
	# 前向向量（相机看向的方向）
	var forward = Vector3(
		-sin_yaw * cos_pitch,
		sin_pitch,
		-cos_yaw * cos_pitch
	).normalized()
	
	# 右向量：始终在水平面上（确保无 roll 旋转）
	var right: Vector3
	if abs(cos_pitch) > 0.001:
		var horizontal_forward = Vector3(-sin_yaw, 0, -cos_yaw).normalized()
		right = Vector3.UP.cross(horizontal_forward).normalized()
	else:
		right = Vector3(cos_yaw, 0, sin_yaw).normalized()
	
	# 上向量：前向与右向的叉积
	var up = forward.cross(right).normalized()
	
	# 构建 Basis（x=right, y=up, z=-forward）
	camera.global_transform.basis = Basis(right, up, -forward)
