// ==================== Matrix Buffer ====================
//
// 直接使用 CPU 端预计算的矩阵数据（从 matrix_buffer 读取）
// 不再重新计算，提高 GPU 性能
//
// 依赖：uniforms.glsl（需要先 include，获得 matrix_buffer 访问）
//
// ==================== 函数索引 ====================
//
// === 相机矩阵 ===
// mat3 get_camera_to_world_rotation()       // 相机到世界旋转矩阵
// mat3 get_world_to_camera_rotation()       // 世界到相机旋转矩阵
// mat4 get_world_to_camera_matrix()         // 世界到相机完整矩阵
// mat4 get_camera_to_world_matrix()         // 相机到世界完整矩阵
//
// === 物体世界变换矩阵 ===
// mat3 get_world_rotation_matrix()          // 物体世界旋转矩阵
// mat3 get_world_rotation_inverse()         // 物体世界旋转逆矩阵
//
// === 投影矩阵 ===
// mat4 get_perspective_projection_matrix()  // 透视投影矩阵
//

// ==================== 相机矩阵（从 matrix_buffer 读取） ====================

mat3 get_camera_to_world_rotation() {
    // 从 matrix_buffer 中构建 mat3（列主序）
    return mat3(
        matrix_buffer.camera_to_world_rot_col0.xyz,  // 列 0
        matrix_buffer.camera_to_world_rot_col1.xyz,  // 列 1
        matrix_buffer.camera_to_world_rot_col2.xyz   // 列 2
    );
}

mat3 get_world_to_camera_rotation() {
    // 从 matrix_buffer 中构建 mat3（列主序）
    return mat3(
        matrix_buffer.world_to_camera_rot_col0.xyz,  // 列 0
        matrix_buffer.world_to_camera_rot_col1.xyz,  // 列 1
        matrix_buffer.world_to_camera_rot_col2.xyz   // 列 2
    );
}

mat4 get_world_to_camera_matrix() {
    // 从 matrix_buffer 中构建 mat4（列主序）
    return mat4(
        matrix_buffer.world_to_camera_col0,  // 列 0
        matrix_buffer.world_to_camera_col1,  // 列 1
        matrix_buffer.world_to_camera_col2,  // 列 2
        matrix_buffer.world_to_camera_col3   // 列 3
    );
}

mat4 get_camera_to_world_matrix() {
    // 从 matrix_buffer 中构建 mat4（列主序）
    return mat4(
        matrix_buffer.camera_to_world_col0,  // 列 0
        matrix_buffer.camera_to_world_col1,  // 列 1
        matrix_buffer.camera_to_world_col2,  // 列 2
        matrix_buffer.camera_to_world_col3   // 列 3
    );
}

// ==================== 物体世界变换矩阵（从 matrix_buffer 读取） ====================

mat3 get_world_rotation_matrix() {
    // 从 matrix_buffer 中构建 mat3（列主序）
    return mat3(
        matrix_buffer.world_rotation_col0.xyz,  // 列 0
        matrix_buffer.world_rotation_col1.xyz,  // 列 1
        matrix_buffer.world_rotation_col2.xyz   // 列 2
    );
}

mat3 get_world_rotation_inverse() {
    // 从 matrix_buffer 中构建 mat3（列主序）
    return mat3(
        matrix_buffer.world_rotation_inv_col0.xyz,  // 列 0
        matrix_buffer.world_rotation_inv_col1.xyz,  // 列 1
        matrix_buffer.world_rotation_inv_col2.xyz   // 列 2
    );
}

// ==================== 投影矩阵（从 matrix_buffer 读取） ====================

mat4 get_perspective_projection_matrix() {
    // 从 matrix_buffer 中构建透视投影矩阵（列主序）
    return mat4(
        matrix_buffer.perspective_proj_col0,  // 列 0
        matrix_buffer.perspective_proj_col1,  // 列 1
        matrix_buffer.perspective_proj_col2,  // 列 2
        matrix_buffer.perspective_proj_col3   // 列 3
    );
}

// ==================== 兼容性函数（保留向后兼容） ====================

// 从欧拉角构建旋转矩阵（仅在需要时使用，推荐使用预计算版本）
mat3 euler_to_rotation_matrix_fallback(vec3 euler) {
    float cx = cos(euler.x), sx = sin(euler.x);
    float cy = cos(euler.y), sy = sin(euler.y);
    float cz = cos(euler.z), sz = sin(euler.z);
    
    // 旋转顺序: Z * Y * X
    return mat3(
        cy * cz,                    cy * sz,                    -sy,
        sx * sy * cz - cx * sz,     sx * sy * sz + cx * cz,     sx * cy,
        cx * sy * cz + sx * sz,     cx * sy * sz - sx * cz,     cx * cy
    );
}
