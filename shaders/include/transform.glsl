// ==================== Transform 变换函数库 ====================
//
// 专注于坐标和向量的变换，输出 vec3 / vec4
// 利用矩阵和参数将坐标或向量从一个空间变换到另一个空间
//
// 依赖：
//   - uniforms.glsl（需要先 include）
//   - matrix_buffer.glsl（需要先 include）
//
// ==================== 函数索引 ====================
//
// === 基础工具 ===
// vec3 get_normalized_center()                              // 获取归一化空间中心点 (0.5, 0.5, 0.5)
//
// === 射线方向计算 ===
// vec3 get_ray_direction(vec2 uv)                           // 获取相机空间射线方向
// vec3 get_world_ray_direction(vec2 uv)                     // 获取世界空间射线方向
//
// === 屏幕空间变换 ===
// vec4 world_to_screen(vec3 pos_world)                      // 世界空间 -> 屏幕空间 (NDC)
// vec3 screen_to_world(vec2 screen_pos, float depth)        // 屏幕空间 (NDC) -> 世界空间
//
// === 局部空间 <-> 世界空间变换 ===
// void transform_ray_to_local(inout vec3 ro, inout vec3 rd) // 世界射线 -> 局部空间
// vec3 transform_position_to_world(vec3 local_pos)          // 局部位置 -> 世界空间
// vec3 transform_normal_to_world(vec3 local_normal)         // 局部法线 -> 世界空间
// vec3 transform_position_to_local(vec3 world_pos)          // 世界位置 -> 局部空间
//
// ==================== 世界空间变换约定 ====================
//
// 核心约定：世界空间中物体大小始终为 1x1x1（无论 page_table_size 多大）
//
// 局部空间（纹理空间）：
//   - 范围：[0, page_table_size]
//   - 中心：(size/2, size/2, size/2)
//
// 世界空间：
//   - 基础大小：1x1x1 单位立方体（中心在 world_pos）
//   - world_pos: 立方体中心的世界位置
//   - world_rot: 围绕中心的旋转（欧拉角，弧度）
//   - world_scl: 围绕中心的缩放（1,1,1 = 1x1x1 立方体）
//
// 变换链：
//   Local -> 归一化到 [0,1] -> 中心化到 [-0.5,0.5] -> 缩放 -> 旋转 -> 世界平移 -> World
//   P_world = world_pos + R(world_rot) * S(world_scl) * (P_local / size - 0.5)

// ==================== 基础工具 ====================

vec3 get_normalized_center() {
    return vec3(0.5);
}

// ==================== 射线方向计算 ====================

// 获取相机空间射线方向（从屏幕 UV 计算）
// Godot 相机坐标系：+X 右，+Y 上，-Z 前（相机看向 -Z）
// 返回的射线方向 z 分量为负，与 Godot 相机朝向一致
vec3 get_ray_direction(vec2 uv) {
    vec2 ndc = uv * 2.0 - 1.0;
    ndc.x *= u_aspect;
    float tan_half_fov = tan(u_fov * 0.5);
    return normalize(vec3(ndc * tan_half_fov, -1.0));
}

// 获取世界空间射线方向
vec3 get_world_ray_direction(vec2 uv) {
    vec3 local_dir = get_ray_direction(uv);
    return get_camera_to_world_rotation() * local_dir;
}

// ==================== 屏幕空间变换 ====================

// 世界空间坐标到屏幕空间坐标（与 VS 投影一致）
// 返回值：xyz 为 NDC 坐标，XY ∈ [-1, 1]，Z ∈ [0, 1] (reversed-z)
// 注意：Y 不翻转，与 VS 的 gl_Position 计算保持一致
vec4 world_to_screen(vec3 pos_world) {
    mat4 view_matrix = get_world_to_camera_matrix();
    vec4 view_pos = view_matrix * vec4(pos_world, 1.0);

    float near = u_near_plane;
    float tan_half_fov = tan(u_fov * 0.5);

    // 相机看向 -Z，所以有效物体的 view_pos.z < 0
    // w = -view_pos.z > 0
    float w = -view_pos.z;
    
    vec4 clip_pos;
    clip_pos.x = view_pos.x / (tan_half_fov * u_aspect);
    clip_pos.y = view_pos.y / tan_half_fov;
    // Reversed-Z: z_ndc = near / w
    clip_pos.z = near;
    clip_pos.w = w;

    // 透视除法，返回 NDC
    return vec4(clip_pos.xyz / w, 1.0);
}

// 屏幕空间坐标到世界空间坐标
// screen_pos: NDC 坐标 (范围 [-1, 1])
// depth: 线性深度值或视图空间的 z 距离
vec3 screen_to_world(vec2 screen_pos, float depth) {
    float tan_half_fov = tan(u_fov * 0.5);
    vec3 view_pos;
    view_pos.x = screen_pos.x * tan_half_fov * u_aspect * depth;
    view_pos.y = screen_pos.y * tan_half_fov * depth;
    view_pos.z = -depth;  // OpenGL 中相机朝向 -Z

    mat4 camera_to_world = get_camera_to_world_matrix();
    vec4 world_pos = camera_to_world * vec4(view_pos, 1.0);

    return world_pos.xyz;
}

// ==================== 局部空间 <-> 世界空间变换 ====================

// 将世界空间射线变换到局部空间
// 使用最长边映射为立方体空间，保持等比例
void transform_ray_to_local(inout vec3 ray_origin, inout vec3 ray_dir) {
    mat3 inv_rot = get_world_rotation_inverse();
    float max_dim = float(u_page_table_max_dim);

    // 逆变换：平移 -> 旋转 -> 缩放 -> 归一化空间转回 page_table 空间
    // 使用最长边作为立方体映射基准
    vec3 p = inv_rot * (ray_origin - u_world_pos) / u_world_scl;
    ray_dir = normalize(inv_rot * ray_dir / u_world_scl);
    ray_origin = (p + 0.5) * max_dim;
}

// 将局部位置变换到世界空间
// 使用最长边映射为立方体空间，保持等比例
vec3 transform_position_to_world(vec3 local_pos) {
    mat3 rot = get_world_rotation_matrix();
    float max_dim = float(u_page_table_max_dim);
    vec3 p = local_pos / max_dim - 0.5;
    return u_world_pos + rot * (p * u_world_scl);
}

// 将局部法线变换到世界空间（处理非均匀缩放）
vec3 transform_normal_to_world(vec3 local_normal) {
    mat3 rot = get_world_rotation_matrix();
    return normalize(rot * (local_normal / u_world_scl));
}

// 将世界位置变换到局部空间
// 使用最长边映射为立方体空间，保持等比例
vec3 transform_position_to_local(vec3 world_pos) {
    mat3 inv_rot = get_world_rotation_inverse();
    float max_dim = float(u_page_table_max_dim);
    vec3 p = inv_rot * (world_pos - u_world_pos) / u_world_scl;
    return (p + 0.5) * max_dim;
}