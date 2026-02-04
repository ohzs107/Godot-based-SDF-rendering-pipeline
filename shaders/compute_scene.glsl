// ==== 函数索引与说明 ====

// SDF 基础库
// float sdf_unit_sphere(vec3 pos)                              // 单位球 SDF
// vec3 transform_to_local(vec3 world_pos, mat4 model_matrix)   // 世界空间到局部空间变换
// float get_scale_factor(mat4 model_matrix)                    // 获取矩阵缩放因子

// 场景定义
// float scene_sdf(vec3 pos)                                    // 当前场景 SDF 组合（遍历所有剪裁盒纹理矩阵）

// 包围盒相关
// vec3 get_sphere_center(mat4 model_matrix)                    // 从矩阵提取球心位置
// float get_sphere_radius(mat4 model_matrix)                   // 从矩阵提取球体半径
// void bbox_init_from_matrices()                               // 根据剪裁盒纹理矩阵初始化球体包围盒

// Page Table 检测与分配
// bool pt_detect_surface()                                     // 检测体素是否包含表面
// uint pt_allocate_block(ivec3 voxel_coord)                    // 分配 block 并写入 page table

// 稀疏索引相关
// void sparse_index_update(ivec3 voxel_coord, uint block_ptr)  // 更新稀疏索引纹理

// Data Atlas 写入
// ivec3 atlas_get_block_origin(uint block_ptr_val)             // 计算 block 在 atlas 中的起始坐标
// void atlas_write_sdf(ivec3 local_offset, float sdf_value)    // 写入 SDF 值到 atlas

#[compute]
#version 450
// 线程组大小为 4x4x4 (每个线程组处理一个 block 的 64 个顶点)
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

// ==================== 资源绑定 ====================
// 物理纹理 (Data Atlas) - 存储 SDF 值
layout(set = 0, binding = 0, r16f) uniform image3D data_atlas;

// Page Table - 直接作为世界体素单位，每个体素对应一个 block
layout(set = 0, binding = 1, r32ui) uniform uimage3D page_table;

// 分配计数器
layout(set = 0, binding = 2, std430) buffer Counter {
    uint value;
} counter;

// 包围盒输出 (暴露给 CPU) - 支持多个包围盒
layout(set = 0, binding = 3, std430) buffer BoundingBoxArray {
    uint bbox_count;          // 包围盒数量计数器
    uint padding[3];          // 对齐到16字节
    ivec4 bbox_data[];        // 动态数组：[bb_min0, bb_max0, bb_min1, bb_max1, ...]
} bounding_box_array;

// 稀疏索引纹理 - 大小为 page_table_size / 4
// 每个体素对应 page_table 的 4×4×4 区域
// 值 > 0 表示该区域内存在活跃的 page_table 条目
layout(set = 0, binding = 4, r32ui) uniform uimage3D sparse_index;

// 剪裁盒纹理矩阵队列 - 物体在3D纹理中的剪裁盒变换
// 结构: [matrix_count, padding[3], mat4_0, mat4_1, ...]
layout(set = 0, binding = 5, std430) readonly buffer ClipTexMatrixArray {
    uint matrix_count;        // 矩阵数量
    uint padding[3];          // 对齐到16字节
    mat4 matrices[];          // 动态数组：剪裁盒纹理矩阵队列
} clip_tex_matrices;

// ==================== Push Constants ======================================
// 与 uniforms.glsl 保持一致的完整结构（128 bytes）
//   packed0: time, aspect, fov, far_plane (16 bytes)
//   packed1: atlas_size, page_table_size.x, page_table_size.y, page_table_size.z (16 bytes)
//   Camera: pos(xyz,viewport_width), forward(xyz,viewport_height), up(xyz,pad) (48 bytes)
//   WorldTransform: pos, rot, scl (48 bytes)

struct Camera {
    vec4 pos;      // xyz=camera position, w=viewport_width
    vec4 forward;  // xyz=camera forward direction, w=viewport_height
    vec4 up;       // xyz=camera up direction, w=padding
};

struct WorldTransform {
    vec4 pos, rot, scl;  // xyz=data, w=padding
};

layout(push_constant) uniform PushConstants {
    vec4 packed0;     // time, aspect, fov, far_plane
    uvec4 packed1;    // atlas_size, page_table_size.x, page_table_size.y, page_table_size.z
    Camera camera;
    WorldTransform world;
} params;

// 时间和屏幕参数
#define u_time params.packed0.x
#define u_aspect params.packed0.y
#define u_fov params.packed0.z
#define u_lod_divisor params.packed0.w    // LOD 除数（1=主 page_table, 4/16/64/128=LOD 级别）

// 虚拟纹理参数
#define u_atlas_size params.packed1.x
#define u_page_table_size_x params.packed1.y  // 当前 LOD 纹理的实际尺寸
#define u_page_table_size_y params.packed1.z
#define u_page_table_size_z params.packed1.w
#define u_page_table_size uvec3(u_page_table_size_x, u_page_table_size_y, u_page_table_size_z)
#define u_sparse_index_size ((u_page_table_size + 3u) / 4u)  // 稀疏索引纹理大小

// 常量定义
#define u_block_size 4u                   // Block 尺寸（常量）
#define u_near_plane 0.1                  // 近裁剪面（常量）

// 相机参数
#define u_cam_pos params.camera.pos.xyz
#define u_cam_forward params.camera.forward.xyz
#define u_cam_up params.camera.up.xyz

// 世界变换参数
#define u_world_pos params.world.pos.xyz
#define u_world_rot params.world.rot.xyz
#define u_world_scl params.world.scl.xyz

// ==================== 共享内存 ====================
shared uint block_ptr;
shared bool block_has_surface;
shared float corner_sdf[64];


// ==================== SDF 基础函数库 ====================

// SDF: 球体（单位球，半径1）
float sdf_unit_sphere(vec3 pos) {
    return length(pos) - 1.0;
}

// 应用 model 矩阵的逆变换，将世界空间坐标变换到物体局部空间
vec3 transform_to_local(vec3 world_pos, mat4 model_matrix) {
    // model_matrix 包含 TRS 变换，其逆变换为 S^-1 * R^-1 * T^-1
    // 对于均匀缩放，可以简化计算
    mat4 inv_model = inverse(model_matrix);
    return (inv_model * vec4(world_pos, 1.0)).xyz;
}

// 获取 model 矩阵的缩放因子（用于 SDF 距离校正）
float get_scale_factor(mat4 model_matrix) {
    // 提取缩放：取矩阵列向量的长度的最小值（保守估计）
    float sx = length(model_matrix[0].xyz);
    float sy = length(model_matrix[1].xyz);
    float sz = length(model_matrix[2].xyz);
    return min(min(sx, sy), sz);
}

// ==================== 场景 SDF 定义 ====================
// 遍历所有 model 矩阵，计算每个物体的 SDF 并取并集
// pos: page_table 空间坐标（已被 lod_divisor 缩放）
float scene_sdf(vec3 pos) {
    // 获取原始 page_table 尺寸
    float lod_div = max(1.0, u_lod_divisor);
    vec3 size = vec3(u_page_table_size) * lod_div;
    float max_dim = max(max(size.x, size.y), size.z);
    
    // 将 pos 归一化到 [0, 1] 范围，然后映射到世界空间
    vec3 normalized_pos = pos / size;
    
    // 初始化 SDF 为最大值（表示空）
    float min_dist = 1e10;
    
    // 遍历所有剪裁盒纹理矩阵
    uint count = min(clip_tex_matrices.matrix_count, 16u);  // 限制最大数量
    for (uint i = 0u; i < count; i++) {
        mat4 model = clip_tex_matrices.matrices[i];
        
        // 将 page_table 空间坐标变换到物体局部空间
        vec3 local_pos = transform_to_local(normalized_pos, model);
        
        // 计算单位球的 SDF
        float local_sdf = sdf_unit_sphere(local_pos);
        
        // 根据缩放因子校正距离
        float scale = get_scale_factor(model);
        float world_sdf = local_sdf * scale;
        
        // 取并集（最小距离）
        min_dist = min(min_dist, world_sdf);
    }
    
    // 如果没有任何矩阵，返回一个默认的大距离值
    if (count == 0u) {
        min_dist = 1e10;
    }
    
    // 将结果缩放回 page_table 空间单位
    return min_dist * max_dim;
}

// ==================== 包围盒函数 ====================

// 从 model 矩阵提取球心位置（归一化空间 [0,1]）
vec3 get_sphere_center(mat4 model_matrix) {
    // model 矩阵的第4列是平移部分
    return model_matrix[3].xyz;
}

// 从 model 矩阵提取球体半径（取最大缩放因子，因为是单位球）
float get_sphere_radius(mat4 model_matrix) {
    float sx = length(model_matrix[0].xyz);
    float sy = length(model_matrix[1].xyz);
    float sz = length(model_matrix[2].xyz);
    return max(max(sx, sy), sz);
}

// 根据剪裁盒纹理矩阵初始化球体包围盒
// （仅第一个 workgroup 执行）
// 注意：剪裁盒局部变换已移至 CPU 端在顶点传入 fragment shader 前应用
void bbox_init_from_matrices() {
    if (all(equal(gl_WorkGroupID, uvec3(0)))) {
        uint count = min(clip_tex_matrices.matrix_count, 16u);
        bounding_box_array.bbox_count = count;
        
        vec3 pt_size = vec3(u_page_table_size);
        
        for (uint i = 0u; i < count; i++) {
            mat4 model = clip_tex_matrices.matrices[i];
            
            // 获取球心和半径（归一化空间）
            vec3 center = get_sphere_center(model);
            float radius = get_sphere_radius(model);
            
            // 计算包围盒（归一化空间）
            vec3 bbox_min_normalized = center - vec3(radius);
            vec3 bbox_max_normalized = center + vec3(radius);
            
            // 转换到 page_table 空间并 clamp 到有效范围
            ivec3 bbox_min = ivec3(floor(bbox_min_normalized * pt_size));
            ivec3 bbox_max = ivec3(ceil(bbox_max_normalized * pt_size));
            
            // Clamp 到 page_table 边界
            bbox_min = max(bbox_min, ivec3(0));
            bbox_max = min(bbox_max, ivec3(pt_size));
            
            // 写入包围盒数据（每个包围盒占用 3 个 ivec4）
            // min: (x, y, z, scale.x), max: (x, y, z, scale.y), transform: (offset.xyz, scale.z)
            // 注意：compute shader 仅写入原始 bbox，变换数据由 CPU 端填写
            uint base_idx = i * 3u;
            bounding_box_array.bbox_data[base_idx] = ivec4(bbox_min, 0);
            bounding_box_array.bbox_data[base_idx + 1u] = ivec4(bbox_max, 0);
            bounding_box_array.bbox_data[base_idx + 2u] = ivec4(0, 0, 0, 0);  // transform 由 CPU 填写
        }
        
        // 如果没有矩阵，创建一个空的默认包围盒
        if (count == 0u) {
            bounding_box_array.bbox_count = 1u;
            bounding_box_array.bbox_data[0] = ivec4(0, 0, 0, 0);
            bounding_box_array.bbox_data[1] = ivec4(0, 0, 0, 0);
            bounding_box_array.bbox_data[2] = ivec4(0, 0, 0, 0);  // transform
        }
    }
}

// ==================== Page Table 检测函数 ====================

// 检测体素是否包含表面（基于 corner_sdf 共享内存）
bool pt_detect_surface() {
    int positive_count = 0;
    int negative_count = 0;
    
    // 检查 voxel 8 个角的 SDF 符号（索引范围 [1,2]）
    for (int z = 1; z <= 2; z++) {
        for (int y = 1; y <= 2; y++) {
            for (int x = 1; x <= 2; x++) {
                int idx = x + y * 4 + z * 16;
                if (corner_sdf[idx] >= 0.0) {
                    positive_count++;
                } else {
                    negative_count++;
                }
                // 同时存在正值和负值 = 表面穿过该体素
                if (positive_count > 0 && negative_count > 0) {
                    return true;
                }
            }
        }
    }
    return false;
}

// 分配新 block 并写入 page table
uint pt_allocate_block(ivec3 voxel_coord) {
    uint new_ptr = atomicAdd(counter.value, 1);
    imageStore(page_table, voxel_coord, uvec4(new_ptr));
    return new_ptr;
}

// ==================== 稀疏索引函数 ====================

// 更新稀疏索引纹理
// voxel_coord: page_table 中的体素坐标
// 将 page_table 中有内容的体素映射到稀疏索引的 4×4×4 块中
void sparse_index_update(ivec3 voxel_coord, uint block_ptr_val) {
    // 计算对应的稀疏索引坐标（page_table 坐标 / 4）
    ivec3 sparse_coord = voxel_coord / 4;
    
    // 边界检查（u_sparse_index_size 是 uvec3）
    ivec3 sparse_size = ivec3(u_sparse_index_size);
    if (any(greaterThanEqual(sparse_coord, sparse_size))) {
        return;
    }
    
    // 使用原子操作标记该稀疏索引块为活跃
    // 存储值 > 0 表示该 4×4×4 区域存在至少一个活跃的 page_table 条目
    // 这里我们存储遇到的第一个 block_ptr（可以扩展为存储更多信息）
    imageAtomicMax(sparse_index, sparse_coord, block_ptr_val);
}

// ==================== Data Atlas 写入函数 ====================

// 计算 block 在 atlas 中的起始坐标
ivec3 atlas_get_block_origin(uint block_ptr_val) {
    int phys = int(block_ptr_val) - 1;  // id 0 保留为空
    if (phys < 0) return ivec3(-1);
    
    int blocks_per_axis = int(u_atlas_size) / int(u_block_size);
    int blocks_per_slice = blocks_per_axis * blocks_per_axis;
    
    int bz = phys / blocks_per_slice;
    int rem = phys % blocks_per_slice;
    int by = rem / blocks_per_axis;
    int bx = rem % blocks_per_axis;
    
    return ivec3(bx, by, bz) * int(u_block_size);
}

// 写入 SDF 值到 atlas
void atlas_write_sdf(ivec3 local_offset, float sdf_value) {
    if (block_ptr == 0) return;
    
    ivec3 block_origin = atlas_get_block_origin(block_ptr);
    if (block_origin.x < 0) return;
    
    ivec3 physical_pos = block_origin + local_offset;
    
    // 边界检查
    if (any(greaterThanEqual(physical_pos, ivec3(u_atlas_size)))) {
        return;
    }
    
    imageStore(data_atlas, physical_pos, vec4(sdf_value));
}

// ==================== 主函数 ====================
void main() {
    ivec3 voxel_coord = ivec3(gl_WorkGroupID);
    uint local_idx = gl_LocalInvocationIndex;
    ivec3 local_offset = ivec3(gl_LocalInvocationID);
    
    // 边界检查（使用当前 LOD 纹理尺寸）
    if (any(greaterThanEqual(voxel_coord, ivec3(u_page_table_size)))) {
        return;
    }
    
    // LOD divisor: 1=主 page_table, 4/16/64/128=LOD 级别
    float lod_div = max(1.0, u_lod_divisor);
    bool is_main_dispatch = (lod_div < 1.5);  // divisor == 1
    
    // 1. 初始化共享变量和包围盒（仅主 dispatch 时初始化 bbox）
    if (local_idx == 0) {
        block_ptr = 0;
        block_has_surface = false;
        if (is_main_dispatch) {
            bbox_init_from_matrices();
        }
    }
    barrier();
    
    // 2. 计算 SDF 值（4×4×4 邻域）
    // 将 voxel_coord 映射到原始 page_table 空间进行 SDF 计算
    // vertex_pos = (voxel_coord + local_offset - 1) * lod_divisor
    vec3 vertex_pos = (vec3(voxel_coord) + vec3(local_offset) - 1.0) * lod_div;
    corner_sdf[local_idx] = scene_sdf(vertex_pos);
    barrier();
    
    // 3. 检测表面并分配资源
    if (local_idx == 0) {
        block_has_surface = pt_detect_surface();
        if (block_has_surface) {
            block_ptr = pt_allocate_block(voxel_coord);
            // 更新稀疏索引纹理
            sparse_index_update(voxel_coord, block_ptr);
        }
    }
    barrier();
    
    // 4. 写入 Atlas
    atlas_write_sdf(local_offset, corner_sdf[local_idx]);
}

