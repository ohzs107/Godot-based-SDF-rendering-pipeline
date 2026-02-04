// ==================== 统一变量和宏定义 ====================
//
// 包含所有shader通用的结构体定义、uniform声明和宏定义
// 该文件应该最先被include，为后续的shader文件提供基础定义
//
// Push Constants 结构（128 bytes）:
//   packed0: time, aspect, fov, far_plane (16 bytes)
//   packed1: atlas_size, page_table_size.x, page_table_size.y, page_table_size.z (16 bytes)
//   Camera: pos(xyz,viewport_width), forward(xyz,viewport_height), up(xyz,pad) (48 bytes)
//   WorldTransform: pos(xyz,pad), rot(xyz,pad), scl(xyz,pad) (48 bytes)
//
// Matrix Buffer 结构（400 bytes）:
//   ... 原有矩阵数据 (384 bytes) ...
//   lod_distances: LOD距离阈值 x=LOD0, y=LOD1, z=LOD2, w=LOD3 (16 bytes)

// ==================== 结构体定义 ====================

struct Camera {
    vec4 pos;      // xyz=camera position, w=viewport_width
    vec4 forward;  // xyz=camera forward direction, w=viewport_height
    vec4 up;       // xyz=camera up direction, w=padding
};

struct WorldTransform {
    vec4 pos, rot, scl;  // xyz=data, w=padding
};

// ==================== Push 3DTexture ====================

layout(set = 0, binding = 0) uniform sampler3D data_atlas;
layout(set = 0, binding = 1) uniform usampler3D page_table;

// ==================== Sparse Index Texture ====================
// 稀疏索引纹理（大小为 page_table_size / 4）
// 每个体素对应 page_table 的 4×4×4 区域
// 值 > 0 表示该区域内存在活跃的 page_table 条目
layout(set = 0, binding = 4) uniform usampler3D sparse_index;

// ==================== LOD Page Tables ====================
// 4 级 LOD page table 纹理，大小分别为 page_table_size 的 1/2, 1/4, 1/8, 1/16
// 共享同一个 data_atlas
layout(set = 0, binding = 5) uniform usampler3D lod_page_table_0;  // 1/2
layout(set = 0, binding = 6) uniform usampler3D lod_page_table_1;  // 1/4
layout(set = 0, binding = 7) uniform usampler3D lod_page_table_2;  // 1/8
layout(set = 0, binding = 8) uniform usampler3D lod_page_table_3;  // 1/16

// ==================== Push Constants ====================

layout(push_constant) uniform PushConstants {
    vec4 packed0;     // time, aspect, fov, far_plane
    uvec4 packed1;    // atlas_size, page_table_size.x, page_table_size.y, page_table_size.z

    Camera camera;
    WorldTransform world;
} params;

// ==================== BoundingBox Buffers ====================

layout(set = 0, binding = 2, std430) readonly buffer BoundingBoxArray {
    uint bbox_count;
    uint padding[3];
    ivec4 bbox_data[];
} bounding_box_array;

// ==================== Matrix Buffer ====================
// 对应 Matrix.gd 中的 build_matrix_buffer() 布局（400 bytes）
// std430 布局，列主序存储
layout(set = 0, binding = 3, std430) readonly buffer MatrixBuffer {
    // camera_to_world_rot (mat3 as 3x vec4, 48 bytes)
    vec4 camera_to_world_rot_col0;   // 列 0
    vec4 camera_to_world_rot_col1;   // 列 1
    vec4 camera_to_world_rot_col2;   // 列 2
    
    // world_to_camera_rot (mat3 as 3x vec4, 48 bytes)
    vec4 world_to_camera_rot_col0;   // 列 0
    vec4 world_to_camera_rot_col1;   // 列 1
    vec4 world_to_camera_rot_col2;   // 列 2
    
    // world_to_camera (mat4 as 4x vec4, 64 bytes)
    vec4 world_to_camera_col0;       // 列 0
    vec4 world_to_camera_col1;       // 列 1
    vec4 world_to_camera_col2;       // 列 2
    vec4 world_to_camera_col3;       // 列 3
    
    // camera_to_world (mat4 as 4x vec4, 64 bytes)
    vec4 camera_to_world_col0;       // 列 0
    vec4 camera_to_world_col1;       // 列 1
    vec4 camera_to_world_col2;       // 列 2
    vec4 camera_to_world_col3;       // 列 3
    
    // world_rotation (mat3 as 3x vec4, 48 bytes)
    vec4 world_rotation_col0;        // 列 0
    vec4 world_rotation_col1;        // 列 1
    vec4 world_rotation_col2;        // 列 2
    
    // world_rotation_inv (mat3 as 3x vec4, 48 bytes)
    vec4 world_rotation_inv_col0;    // 列 0
    vec4 world_rotation_inv_col1;    // 列 1
    vec4 world_rotation_inv_col2;    // 列 2
    
    // perspective_proj (mat4 as 4x vec4, 64 bytes)
    vec4 perspective_proj_col0;      // 列 0
    vec4 perspective_proj_col1;      // 列 1
    vec4 perspective_proj_col2;      // 列 2
    vec4 perspective_proj_col3;      // 列 3
    
    // lod_distances (vec4, 16 bytes) - LOD 距离阈值，运行时可调
    vec4 lod_distances;
} matrix_buffer;

// ==================== 便捷宏定义 ====================

// 时间和屏幕参数
#define u_time params.packed0.x           // 当前时间（秒）
#define u_aspect params.packed0.y         // 屏幕宽高比
#define u_fov params.packed0.z            // 相机垂直视场角（弧度）
#define u_far_plane params.packed0.w      // 远裁剪面

// 虚拟纹理参数
#define u_atlas_size params.packed1.x     // 物理体素纹理（atlas）尺寸
#define u_page_table_size_x params.packed1.y // 虚拟体素空间 X 尺寸
#define u_page_table_size_y params.packed1.z // 虚拟体素空间 Y 尺寸
#define u_page_table_size_z params.packed1.w // 虚拟体素空间 Z 尺寸
#define u_page_table_size uvec3(u_page_table_size_x, u_page_table_size_y, u_page_table_size_z) // uvec3 便捷宏
#define u_page_table_max_dim max(max(u_page_table_size_x, u_page_table_size_y), u_page_table_size_z) // 最长边（用于立方体映射）
#define u_sparse_index_size ((u_page_table_size + 3u) / 4u) // 稀疏索引纹理大小（向上取整）

// 常量定义
#define u_block_size 4u                   // Block 尺寸（常量）
#define u_near_plane 0.1                  // 近裁剪面（常量）
#define SPARSE_BLOCK_SIZE 4               // 每个稀疏索引体素对应的 page_table 区域边长

// 相机参数
#define u_cam_pos params.camera.pos.xyz       // 相机世界位置
#define u_cam_forward params.camera.forward.xyz // 相机前向方向
#define u_cam_up params.camera.up.xyz         // 相机上向量

// 视口参数（利用 Camera 结构的 w 分量）
#define u_viewport_width params.camera.pos.w      // 视口宽度（像素）
#define u_viewport_height params.camera.forward.w // 视口高度（像素）

// 世界变换参数
#define u_world_pos params.world.pos.xyz   // 世界空间位置
#define u_world_rot params.world.rot.xyz   // 世界空间旋转（欧拉角，弧度）
#define u_world_scl params.world.scl.xyz   // 世界空间缩放

// LOD 距离阈值（从 matrix_buffer 读取，运行时可调）
#define u_lod_distance_0 matrix_buffer.lod_distances.x  // LOD 0 距离阈值
#define u_lod_distance_1 matrix_buffer.lod_distances.y  // LOD 1 距离阈值
#define u_lod_distance_2 matrix_buffer.lod_distances.z  // LOD 2 距离阈值
#define u_lod_distance_3 matrix_buffer.lod_distances.w  // LOD 3 距离阈值
#define u_lod_distances matrix_buffer.lod_distances     // vec4 形式的 LOD 距离阈值