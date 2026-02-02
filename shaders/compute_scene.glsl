// ==== 函数索引与说明 ====

// SDF 基础库
// float sdf_torus(vec3 pos, vec3 center, vec2 radii)           // 圆环 SDF

// 场景定义
// float scene_sdf(vec3 pos)                                    // 当前场景 SDF 组合

// 包围盒相关
// void bbox_init_counter(uint initial_count)                   // 初始化包围盒计数器
// void bbox_atomic_expand(ivec3 voxel_coord, int margin)       // 原子扩展包围盒边界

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

// ==================== Push Constants ====================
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

// SDF: 圆环 (torus)
float sdf_torus(vec3 pos, vec3 center, vec2 radii) {
    vec3 p = pos - center;
    vec2 q = vec2(length(p.xz) - radii.x, p.y);
    return length(q) - radii.y;
}

// ==================== 场景 SDF 定义 ====================
// 在此定义当前场景的 SDF（可自由组合上述基础函数）
// 使用 page_table_size 的最长边映射为立方体进行采样
// 注意：pos 参数已经是原始 page_table 空间坐标（被 lod_divisor 缩放过）
float scene_sdf(vec3 pos) {
    // 获取原始 page_table 尺寸（当前尺寸 * lod_divisor）
    float lod_div = max(1.0, u_lod_divisor);
    vec3 size = vec3(u_page_table_size) * lod_div;
    
    // 使用最长边作为立方体边长，将非立方体映射到立方体空间
    float max_dim = max(max(size.x, size.y), size.z);
    
    // 将 pos 从 page_table 空间 [0, size] 映射到立方体空间 [0, max_dim]
    // 保持各轴比例一致，以最长边为基准
    vec3 cube_pos = pos;  // 坐标不变，SDF 在立方体空间中定义
    
    // 圆环在立方体空间的中心和大小
    vec3 center = size * 0.5;  // 场景中心
    vec2 scaled_radii = vec2(1.0, 0.3) * max_dim * 0.25;  // 以最长边为基准缩放
    
    return sdf_torus(cube_pos, center, scaled_radii);
}

// ==================== 包围盒函数 ====================

// 初始化包围盒计数器（仅第一个 workgroup 执行）
void bbox_init_counter(uint initial_count) {
    if (all(equal(gl_WorkGroupID, uvec3(0)))) {
        bounding_box_array.bbox_count = initial_count;
        // 初始化 bbox_data 数组的初始值
        // bbox_data[0] = min (初始值设为 page_table_size，atomicMin会更新为实际最小值)
        // bbox_data[1] = max (初始值设为 0，atomicMax会更新为实际最大值)
        ivec3 page_size = ivec3(u_page_table_size);
        bounding_box_array.bbox_data[0] = ivec4(page_size, 0);
        bounding_box_array.bbox_data[1] = ivec4(0, 0, 0, 0);
    }
}

// 使用原子操作扩展全局包围盒
void bbox_atomic_expand(ivec3 voxel_coord, int margin) {
    atomicMin(bounding_box_array.bbox_data[0].x, voxel_coord.x - margin);
    atomicMin(bounding_box_array.bbox_data[0].y, voxel_coord.y - margin);
    atomicMin(bounding_box_array.bbox_data[0].z, voxel_coord.z - margin);
    atomicMax(bounding_box_array.bbox_data[1].x, voxel_coord.x + margin + 1);
    atomicMax(bounding_box_array.bbox_data[1].y, voxel_coord.y + margin + 1);
    atomicMax(bounding_box_array.bbox_data[1].z, voxel_coord.z + margin + 1);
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
            bbox_init_counter(1);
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
            // 仅主 dispatch 时更新包围盒（LOD 的包围盒与主 page_table 相同）
            if (is_main_dispatch) {
                bbox_atomic_expand(voxel_coord, 1);
            }
            // 更新稀疏索引纹理
            sparse_index_update(voxel_coord, block_ptr);
        }
    }
    barrier();
    
    // 4. 写入 Atlas
    atlas_write_sdf(local_offset, corner_sdf[local_idx]);
}

