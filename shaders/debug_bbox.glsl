#[vertex]
#version 450

// 包围盒的 8 个顶点索引 (通过 gl_VertexIndex 生成)
// 线框渲染：24 条边 = 24 个线段 = 48 个顶点

layout(location = 0) in vec3 inPosition; // 虽然不使用，但需要定义

layout(push_constant) uniform PushConstants {
    vec4 packed0;    // x=time, y=aspect, z=fov(radians), w=padding
    uvec4 packed1;   // x=atlas_size, y=page_table_size_x, z=page_table_size_y, w=page_table_size_z
    vec4 cam_pos;    // xyz=camera position, w=padding
    vec4 cam_forward;// xyz=camera forward direction, w=padding
    vec4 cam_up;     // xyz=camera up direction, w=padding
    vec4 bb_min;     // xyz=bounding box min, w=padding
    vec4 bb_max;     // xyz=bounding box max, w=padding
    vec4 world_pos;  // xyz=page_table world position, w=padding
    vec4 world_rot;  // xyz=euler angles (radians), w=padding
    vec4 world_scl;  // xyz=scale, w=padding
} params;

#define u_aspect params.packed0.y
#define u_fov params.packed0.z
#define u_page_table_size uvec3(params.packed1.y, params.packed1.z, params.packed1.w)
#define u_page_table_max_dim max(max(params.packed1.y, params.packed1.z), params.packed1.w) // 最长边
#define u_world_pos params.world_pos.xyz
#define u_world_rot params.world_rot.xyz
#define u_world_scl params.world_scl.xyz

// 欧拉角转旋转矩阵（局部定义，因为此文件有独立的 push constant 布局）
mat3 euler_to_rotation_matrix(vec3 euler) {
    float cx = cos(euler.x), sx = sin(euler.x);
    float cy = cos(euler.y), sy = sin(euler.y);
    float cz = cos(euler.z), sz = sin(euler.z);
    return mat3(
        cy * cz,                    cy * sz,                    -sy,
        sx * sy * cz - cx * sz,     sx * sy * sz + cx * cz,     sx * cy,
        cx * sy * cz + sx * sz,     cx * sy * sz - sx * cz,     cx * cy
    );
}

// 局部位置到世界空间变换（使用最长边映射为立方体）
vec3 local_to_world(vec3 local_pos) {
    mat3 rot = euler_to_rotation_matrix(u_world_rot);
    float max_dim = float(u_page_table_max_dim);
    vec3 p = local_pos / max_dim - 0.5;
    return u_world_pos + rot * (p * u_world_scl);
}

layout(location = 0) out vec3 fragColor;

// 包围盒 8 个角的局部偏移
const vec3 CORNER_OFFSETS[8] = vec3[8](
    vec3(0.0, 0.0, 0.0),  // 0: 左下后
    vec3(1.0, 0.0, 0.0),  // 1: 右下后
    vec3(1.0, 1.0, 0.0),  // 2: 右上后
    vec3(0.0, 1.0, 0.0),  // 3: 左上后
    vec3(0.0, 0.0, 1.0),  // 4: 左下前
    vec3(1.0, 0.0, 1.0),  // 5: 右下前
    vec3(1.0, 1.0, 1.0),  // 6: 右上前
    vec3(0.0, 1.0, 1.0)   // 7: 左上前
);

// 12 条边，每条边 2 个顶点索引
const int EDGE_INDICES[24] = int[24](
    // 底面 4 条边
    0, 1,  1, 2,  2, 3,  3, 0,
    // 顶面 4 条边
    4, 5,  5, 6,  6, 7,  7, 4,
    // 垂直 4 条边
    0, 4,  1, 5,  2, 6,  3, 7
);

// 从 forward 和 up 向量创建相机矩阵
mat3 create_camera_matrix(vec3 forward, vec3 up) {
    vec3 right = normalize(cross(forward, up));
    vec3 camUp = cross(right, forward);
    return mat3(right, camUp, forward);
}

void main() {
    // 获取当前边的顶点索引
    int edge_vertex = gl_VertexIndex;
    int corner_idx = EDGE_INDICES[edge_vertex];
    
    // 计算局部坐标（page_table 空间）
    vec3 bb_min = params.bb_min.xyz;
    vec3 bb_max = params.bb_max.xyz;
    vec3 local_pos = bb_min + CORNER_OFFSETS[corner_idx] * (bb_max - bb_min);
    
    // 应用世界变换：将局部坐标变换到世界空间
    vec3 world_pos = local_to_world(local_pos);
    
    // 相机变换
    vec3 cam_pos = params.cam_pos.xyz;
    vec3 cam_forward = normalize(params.cam_forward.xyz);
    vec3 cam_up = normalize(params.cam_up.xyz);
    mat3 cam_matrix = create_camera_matrix(cam_forward, cam_up);
    
    // 世界坐标转相机空间
    vec3 view_pos = transpose(cam_matrix) * (world_pos - cam_pos);
    
    // 透视投影
    float tanHalfFov = tan(u_fov * 0.5);
    float near = 0.1;
    float far = 1000.0;
    
    // 手动透视投影
    vec4 clip_pos;
    clip_pos.x = view_pos.x / (tanHalfFov * u_aspect);
    clip_pos.y = view_pos.y / tanHalfFov;
    clip_pos.z = (view_pos.z * (far + near) - 2.0 * far * near) / (far - near);
    clip_pos.w = view_pos.z;
    
    gl_Position = clip_pos;
    
    // 绿色线框
    fragColor = vec3(0.0, 1.0, 0.0);
}

#[fragment]
#version 450

layout(location = 0) in vec3 fragColor;
layout(location = 0) out vec4 outColor;

void main() {
    outColor = vec4(fragColor, 1.0);
}
