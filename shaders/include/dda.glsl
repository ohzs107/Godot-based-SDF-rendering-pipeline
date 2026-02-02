// ==================== 3D DDA 遍历函数库 ====================
// 数字微分分析器（Digital Differential Analyzer）实现
// 用于高效遍历 3D 网格空间
//
// 依赖: 
//   - uniforms.glsl (提供 u_page_table_size, SPARSE_BLOCK_SIZE 等宏)
//   - aabb.glsl (提供 ray_aabb_intersection 函数，需在主文件中 include)
//
// 注意: Godot 不支持嵌套 #include，必须在主 shader 文件中按正确顺序包含:
//   1. aabb.glsl
//   2. dda.glsl
//   3. ray_tracing.glsl

// 两级 DDA 遍历架构:
// 1. 第一级 (Sparse Index): 遍历 sparse_index 纹理，每个体素对应 page_table 的 4×4×4 区域
//    - 快速跳过完全空白的大区域
//    - sparse_index 值 > 0 表示该区域内存在活跃的 page_table 条目
// 2. 第二级 (Page Table): 对有内容的 4×4×4 区域进行细粒度 DDA 遍历
//    - 在 page_table 中查找具体的 voxel 数据
//    - 执行解析求交计算

// ==================== 常量 ====================
const int MAX_SPARSE_STEPS = 128; // 稀疏索引 DDA 最大步数
const int MAX_FINE_STEPS = 64;    // 细粒度 DDA 最大步数（每个 sparse block 内）
const int MAX_STEPS = 512;        // 总步数限制（后备方案）
const float MAX_DIST = 500.0;     // 支持更远距离
const float DDA_EPSILON = 1e-5;   // DDA 遍历专用精度阈值

// ==================== DDA 状态结构体 ====================

// DDA 遍历状态
struct DDAState {
    ivec3 voxel;      // 当前体素坐标
    ivec3 step;       // 步进方向 (-1, 0, 或 1)
    vec3 tMaxVec;     // 到达下一个边界的 t 值
    vec3 tDelta;      // 每步的 t 增量
    vec3 origin;      // 遍历起点
    vec3 dir;         // 射线方向
};

// ==================== DDA 基础操作 ====================

// 初始化 DDA 状态
// origin: 射线起点（在网格空间中）
// dir: 射线方向
// grid_size: 网格尺寸
DDAState init_dda(vec3 origin, vec3 dir, int grid_size) {
    DDAState state;
    state.origin = origin;
    state.dir = dir;
    
    // 精确初始 voxel 计算：先 clamp 到有效范围再 floor
    vec3 clamped_origin = clamp(origin, vec3(DDA_EPSILON), vec3(float(grid_size) - DDA_EPSILON));
    state.voxel = ivec3(floor(clamped_origin));
    state.voxel = clamp(state.voxel, ivec3(0), ivec3(grid_size - 1));
    
    // 计算步进方向（处理射线方向接近零的情况）
    state.step.x = (abs(dir.x) < DDA_EPSILON) ? 0 : ((dir.x > 0.0) ? 1 : -1);
    state.step.y = (abs(dir.y) < DDA_EPSILON) ? 0 : ((dir.y > 0.0) ? 1 : -1);
    state.step.z = (abs(dir.z) < DDA_EPSILON) ? 0 : ((dir.z > 0.0) ? 1 : -1);
    
    // 计算 tDelta（对于接近零的方向分量，使用极大值避免沿该轴步进）
    state.tDelta.x = (abs(dir.x) < DDA_EPSILON) ? 1e30 : abs(1.0 / dir.x);
    state.tDelta.y = (abs(dir.y) < DDA_EPSILON) ? 1e30 : abs(1.0 / dir.y);
    state.tDelta.z = (abs(dir.z) < DDA_EPSILON) ? 1e30 : abs(1.0 / dir.z);
    
    // 计算初始 tMaxVec（到达下一个 voxel 边界的 t 值）
    vec3 voxelBound;
    voxelBound.x = float(state.voxel.x) + ((state.step.x > 0) ? 1.0 : 0.0);
    voxelBound.y = float(state.voxel.y) + ((state.step.y > 0) ? 1.0 : 0.0);
    voxelBound.z = float(state.voxel.z) + ((state.step.z > 0) ? 1.0 : 0.0);
    
    state.tMaxVec.x = (abs(dir.x) < DDA_EPSILON) ? 1e30 : (voxelBound.x - origin.x) / dir.x;
    state.tMaxVec.y = (abs(dir.y) < DDA_EPSILON) ? 1e30 : (voxelBound.y - origin.y) / dir.y;
    state.tMaxVec.z = (abs(dir.z) < DDA_EPSILON) ? 1e30 : (voxelBound.z - origin.z) / dir.z;
    state.tMaxVec = max(state.tMaxVec, vec3(0.0));  // 确保非负
    
    return state;
}

// DDA 单步前进
// 使用 <= + epsilon 比较，允许多轴同时步进（正确处理角落情况）
void dda_step(inout DDAState state) {
    float min_t = min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
    
    if (state.tMaxVec.x <= min_t + DDA_EPSILON) {
        state.voxel.x += state.step.x;
        state.tMaxVec.x += state.tDelta.x;
    }
    if (state.tMaxVec.y <= min_t + DDA_EPSILON) {
        state.voxel.y += state.step.y;
        state.tMaxVec.y += state.tDelta.y;
    }
    if (state.tMaxVec.z <= min_t + DDA_EPSILON) {
        state.voxel.z += state.step.z;
        state.tMaxVec.z += state.tDelta.z;
    }
}

// 获取当前 DDA 的最小 t 值
float dda_get_min_t(DDAState state) {
    return min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
}

// 检查 voxel 是否在有效范围内
bool dda_in_bounds(ivec3 voxel, int grid_size) {
    return !any(lessThan(voxel, ivec3(0))) && !any(greaterThanEqual(voxel, ivec3(grid_size)));
}

// ==================== DDA 辅助函数 ====================

// 计算 DDA 步进方向
ivec3 dda_compute_step(vec3 ray_dir) {
    return ivec3(
        (abs(ray_dir.x) < DDA_EPSILON) ? 0 : ((ray_dir.x > 0.0) ? 1 : -1),
        (abs(ray_dir.y) < DDA_EPSILON) ? 0 : ((ray_dir.y > 0.0) ? 1 : -1),
        (abs(ray_dir.z) < DDA_EPSILON) ? 0 : ((ray_dir.z > 0.0) ? 1 : -1)
    );
}

// 计算 DDA tDelta（每跨越一个体素所需的 t 增量）
vec3 dda_compute_tDelta(vec3 ray_dir, float voxel_size) {
    return vec3(
        (abs(ray_dir.x) < DDA_EPSILON) ? 1e30 : abs(voxel_size / ray_dir.x),
        (abs(ray_dir.y) < DDA_EPSILON) ? 1e30 : abs(voxel_size / ray_dir.y),
        (abs(ray_dir.z) < DDA_EPSILON) ? 1e30 : abs(voxel_size / ray_dir.z)
    );
}

// 计算 DDA 初始 tMax（到达下一个体素边界所需的 t）
vec3 dda_compute_tMax(vec3 ray_origin, vec3 ray_dir, vec3 voxel_bound) {
    return vec3(
        (abs(ray_dir.x) < DDA_EPSILON) ? 1e30 : (voxel_bound.x - ray_origin.x) / ray_dir.x,
        (abs(ray_dir.y) < DDA_EPSILON) ? 1e30 : (voxel_bound.y - ray_origin.y) / ray_dir.y,
        (abs(ray_dir.z) < DDA_EPSILON) ? 1e30 : (voxel_bound.z - ray_origin.z) / ray_dir.z
    );
}

// 计算体素边界坐标
vec3 dda_compute_voxel_bound(ivec3 voxel, ivec3 step, float voxel_size) {
    return vec3(
        float(voxel.x) * voxel_size + ((step.x > 0) ? voxel_size : 0.0),
        float(voxel.y) * voxel_size + ((step.y > 0) ? voxel_size : 0.0),
        float(voxel.z) * voxel_size + ((step.z > 0) ? voxel_size : 0.0)
    );
}

// ==================== 稀疏索引 DDA (第一级) ====================

// 稀疏索引 DDA 状态
struct SparseDDAState {
    ivec3 voxel;          // sparse_index 中的体素坐标
    ivec3 step;           // 步进方向
    vec3 tMaxVec;         // 到达下一个 sparse block 边界的 t 值（在 page_table 空间）
    vec3 tDelta;          // 每步的 t 增量（= SPARSE_BLOCK_SIZE / |dir|）
    vec3 traversal_origin; // page_table 空间中的遍历起点
    vec3 dir;             // 射线方向
    ivec3 sparse_size;    // sparse_index 纹理尺寸（支持各轴独立）
};

// 初始化稀疏索引 DDA
// traversal_origin: page_table 空间中的遍历起点
// dir: 射线方向
// sparse_size: sparse_index 纹理尺寸（各轴独立）
SparseDDAState init_sparse_dda(vec3 traversal_origin, vec3 dir, ivec3 sparse_size) {
    SparseDDAState state;
    state.traversal_origin = traversal_origin;
    state.dir = dir;
    state.sparse_size = sparse_size;
    
    // 将 page_table 坐标转换到 sparse_index 空间
    vec3 sparse_origin = traversal_origin / float(SPARSE_BLOCK_SIZE);
    
    // 计算初始 sparse voxel
    vec3 clamped_sparse_origin = clamp(sparse_origin, vec3(DDA_EPSILON), vec3(sparse_size) - vec3(DDA_EPSILON));
    state.voxel = ivec3(floor(clamped_sparse_origin));
    state.voxel = clamp(state.voxel, ivec3(0), sparse_size - ivec3(1));
    
    // 计算步进方向
    state.step.x = (abs(dir.x) < DDA_EPSILON) ? 0 : ((dir.x > 0.0) ? 1 : -1);
    state.step.y = (abs(dir.y) < DDA_EPSILON) ? 0 : ((dir.y > 0.0) ? 1 : -1);
    state.step.z = (abs(dir.z) < DDA_EPSILON) ? 0 : ((dir.z > 0.0) ? 1 : -1);
    
    // 计算 tDelta（sparse 空间中一个单位 = page_table 中 SPARSE_BLOCK_SIZE 个单位）
    state.tDelta.x = (abs(dir.x) < DDA_EPSILON) ? 1e30 : abs(float(SPARSE_BLOCK_SIZE) / dir.x);
    state.tDelta.y = (abs(dir.y) < DDA_EPSILON) ? 1e30 : abs(float(SPARSE_BLOCK_SIZE) / dir.y);
    state.tDelta.z = (abs(dir.z) < DDA_EPSILON) ? 1e30 : abs(float(SPARSE_BLOCK_SIZE) / dir.z);
    
    // 计算初始 tMaxVec（在 page_table 空间中计算）
    vec3 sparse_voxel_bound;
    sparse_voxel_bound.x = float(state.voxel.x * SPARSE_BLOCK_SIZE) + ((state.step.x > 0) ? float(SPARSE_BLOCK_SIZE) : 0.0);
    sparse_voxel_bound.y = float(state.voxel.y * SPARSE_BLOCK_SIZE) + ((state.step.y > 0) ? float(SPARSE_BLOCK_SIZE) : 0.0);
    sparse_voxel_bound.z = float(state.voxel.z * SPARSE_BLOCK_SIZE) + ((state.step.z > 0) ? float(SPARSE_BLOCK_SIZE) : 0.0);
    
    state.tMaxVec.x = (abs(dir.x) < DDA_EPSILON) ? 1e30 : (sparse_voxel_bound.x - traversal_origin.x) / dir.x;
    state.tMaxVec.y = (abs(dir.y) < DDA_EPSILON) ? 1e30 : (sparse_voxel_bound.y - traversal_origin.y) / dir.y;
    state.tMaxVec.z = (abs(dir.z) < DDA_EPSILON) ? 1e30 : (sparse_voxel_bound.z - traversal_origin.z) / dir.z;
    state.tMaxVec = max(state.tMaxVec, vec3(0.0));
    
    return state;
}

// 稀疏 DDA 单步前进
void sparse_dda_step(inout SparseDDAState state) {
    float min_t = min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
    
    if (state.tMaxVec.x <= min_t + DDA_EPSILON) {
        state.voxel.x += state.step.x;
        state.tMaxVec.x += state.tDelta.x;
    }
    if (state.tMaxVec.y <= min_t + DDA_EPSILON) {
        state.voxel.y += state.step.y;
        state.tMaxVec.y += state.tDelta.y;
    }
    if (state.tMaxVec.z <= min_t + DDA_EPSILON) {
        state.voxel.z += state.step.z;
        state.tMaxVec.z += state.tDelta.z;
    }
}

// 获取稀疏 DDA 的最小 t 值
float sparse_dda_get_min_t(SparseDDAState state) {
    return min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
}

// 检查 sparse voxel 是否在有效范围内
bool sparse_dda_in_bounds(SparseDDAState state) {
    return !any(lessThan(state.voxel, ivec3(0))) && !any(greaterThanEqual(state.voxel, state.sparse_size));
}

// ==================== Page Table DDA (第二级) ====================

// Page Table 细粒度 DDA 状态
struct FineDDAState {
    ivec3 voxel;          // page_table 中的体素坐标
    ivec3 step;           // 步进方向
    vec3 tMaxVec;         // 到达下一个 voxel 边界的 t 值
    vec3 tDelta;          // 每步的 t 增量
    vec3 block_origin;    // 当前 sparse block 内的遍历起点
    vec3 dir;             // 射线方向
    ivec3 block_min;      // 当前 sparse block 在 page_table 中的最小坐标
    ivec3 block_max;      // 当前 sparse block 在 page_table 中的最大坐标
    float block_t_offset; // 从射线原点到 block 入口的 t 偏移
};

// 初始化细粒度 Page Table DDA
// sparse_voxel: sparse_index 中的体素坐标
// local_ray_origin: page_table 空间中的射线原点
// local_ray_dir: 射线方向
// 返回: 是否成功初始化（如果射线未击中该 block 则返回 false）
bool init_fine_dda(ivec3 sparse_voxel, vec3 local_ray_origin, vec3 local_ray_dir, out FineDDAState state) {
    state.dir = local_ray_dir;
    
    // 计算该 sparse block 对应的 page_table 区域
    state.block_min = sparse_voxel * SPARSE_BLOCK_SIZE;
    state.block_max = state.block_min + ivec3(SPARSE_BLOCK_SIZE);
    
    // 限制在 page_table 范围内
    state.block_max = min(state.block_max, ivec3(u_page_table_size));
    
    vec3 block_min_f = vec3(state.block_min);
    vec3 block_max_f = vec3(state.block_max);
    
    // 计算射线与该 block 区域的交点
    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, block_min_f, block_max_f, tMin, tMax)) {
        return false;
    }
    
    // 计算进入该 block 的起点
    state.block_origin = local_ray_origin;
    state.block_t_offset = 0.0;
    if (tMin > 0.0) {
        state.block_t_offset = tMin + DDA_EPSILON;
        state.block_origin = local_ray_origin + local_ray_dir * state.block_t_offset;
    }
    
    // 初始化细粒度 DDA
    vec3 clamped_block_origin = clamp(state.block_origin, block_min_f + vec3(DDA_EPSILON), block_max_f - vec3(DDA_EPSILON));
    state.voxel = ivec3(floor(clamped_block_origin));
    state.voxel = clamp(state.voxel, state.block_min, state.block_max - ivec3(1));
    
    // 计算步进方向
    state.step.x = (abs(local_ray_dir.x) < DDA_EPSILON) ? 0 : ((local_ray_dir.x > 0.0) ? 1 : -1);
    state.step.y = (abs(local_ray_dir.y) < DDA_EPSILON) ? 0 : ((local_ray_dir.y > 0.0) ? 1 : -1);
    state.step.z = (abs(local_ray_dir.z) < DDA_EPSILON) ? 0 : ((local_ray_dir.z > 0.0) ? 1 : -1);
    
    // 计算 tDelta
    state.tDelta.x = (abs(local_ray_dir.x) < DDA_EPSILON) ? 1e30 : abs(1.0 / local_ray_dir.x);
    state.tDelta.y = (abs(local_ray_dir.y) < DDA_EPSILON) ? 1e30 : abs(1.0 / local_ray_dir.y);
    state.tDelta.z = (abs(local_ray_dir.z) < DDA_EPSILON) ? 1e30 : abs(1.0 / local_ray_dir.z);
    
    // 计算初始 tMaxVec
    vec3 voxelBound;
    voxelBound.x = float(state.voxel.x) + ((state.step.x > 0) ? 1.0 : 0.0);
    voxelBound.y = float(state.voxel.y) + ((state.step.y > 0) ? 1.0 : 0.0);
    voxelBound.z = float(state.voxel.z) + ((state.step.z > 0) ? 1.0 : 0.0);
    
    state.tMaxVec.x = (abs(local_ray_dir.x) < DDA_EPSILON) ? 1e30 : (voxelBound.x - state.block_origin.x) / local_ray_dir.x;
    state.tMaxVec.y = (abs(local_ray_dir.y) < DDA_EPSILON) ? 1e30 : (voxelBound.y - state.block_origin.y) / local_ray_dir.y;
    state.tMaxVec.z = (abs(local_ray_dir.z) < DDA_EPSILON) ? 1e30 : (voxelBound.z - state.block_origin.z) / local_ray_dir.z;
    state.tMaxVec = max(state.tMaxVec, vec3(0.0));
    
    return true;
}

// 细粒度 DDA 单步前进
void fine_dda_step(inout FineDDAState state) {
    float min_t = min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
    
    if (state.tMaxVec.x <= min_t + DDA_EPSILON) {
        state.voxel.x += state.step.x;
        state.tMaxVec.x += state.tDelta.x;
    }
    if (state.tMaxVec.y <= min_t + DDA_EPSILON) {
        state.voxel.y += state.step.y;
        state.tMaxVec.y += state.tDelta.y;
    }
    if (state.tMaxVec.z <= min_t + DDA_EPSILON) {
        state.voxel.z += state.step.z;
        state.tMaxVec.z += state.tDelta.z;
    }
}

// 检查细粒度 voxel 是否还在当前 sparse block 范围内
bool fine_dda_in_block(FineDDAState state) {
    return !any(lessThan(state.voxel, state.block_min)) && !any(greaterThanEqual(state.voxel, state.block_max));
}

// ==================== 通用 LOD DDA ====================
// 可缩放的 DDA 遍历，支持任意体素大小（用于 LOD 系统）

// LOD DDA 状态结构
struct LodDDAState {
    ivec3 voxel;          // 当前体素坐标（在 LOD 空间）
    ivec3 step;           // 步进方向
    vec3 tMaxVec;         // 到达下一个体素边界的 t 值
    vec3 tDelta;          // 每步的 t 增量
    vec3 origin;          // 遍历起点（在 LOD 空间）
    vec3 dir;             // 射线方向（原始方向）
    ivec3 grid_size;      // LOD 网格尺寸
    float t_offset;       // 从射线原点到遍历起点的 t 值（在 LOD 空间）
};

// 初始化 LOD DDA
// scaled_origin: LOD 空间中的射线原点（原始原点 / divisor）
// ray_dir: 原始射线方向（未缩放）
// grid_size: LOD 纹理尺寸（各轴可不同）
// 返回: 是否成功初始化（如果射线未与网格相交则返回 false）
bool init_lod_dda(vec3 scaled_origin, vec3 ray_dir, ivec3 grid_size, out LodDDAState state) {
    state.dir = ray_dir;
    state.grid_size = grid_size;
    state.origin = scaled_origin;
    
    // 计算射线与 LOD 空间 AABB 的交点
    vec3 grid_min = vec3(0.0);
    vec3 grid_max = vec3(grid_size);
    
    float tMin, tMax;
    if (!ray_aabb_intersection(scaled_origin, ray_dir, grid_min, grid_max, tMin, tMax)) {
        return false;
    }
    
    // 检查 tMax 是否为有效值（避免无限循环）
    if (tMax < 0.0 || tMax > 1e10) {
        return false;
    }
    
    // 移动到 LOD 空间的起点
    vec3 traversal_origin = scaled_origin;
    state.t_offset = 0.0;
    if (tMin > 0.0) {
        state.t_offset = tMin + DDA_EPSILON;
        traversal_origin = scaled_origin + ray_dir * state.t_offset;
    }
    
    // 初始化体素坐标
    vec3 clamped_origin = clamp(traversal_origin, vec3(DDA_EPSILON), vec3(grid_size) - vec3(DDA_EPSILON));
    state.voxel = ivec3(floor(clamped_origin));
    state.voxel = clamp(state.voxel, ivec3(0), grid_size - ivec3(1));
    
    // 计算步进方向和 tDelta（体素大小为 1）
    state.step = dda_compute_step(ray_dir);
    state.tDelta = dda_compute_tDelta(ray_dir, 1.0);
    
    // 计算初始 tMaxVec
    vec3 voxelBound = vec3(state.voxel) + vec3(greaterThan(state.step, ivec3(0)));
    state.tMaxVec = max(dda_compute_tMax(clamped_origin, ray_dir, voxelBound), vec3(0.0));
    
    return true;
}

// LOD DDA 单步前进
void lod_dda_step(inout LodDDAState state) {
    float min_t = min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
    
    if (state.tMaxVec.x <= min_t + DDA_EPSILON) {
        state.voxel.x += state.step.x;
        state.tMaxVec.x += state.tDelta.x;
    }
    if (state.tMaxVec.y <= min_t + DDA_EPSILON) {
        state.voxel.y += state.step.y;
        state.tMaxVec.y += state.tDelta.y;
    }
    if (state.tMaxVec.z <= min_t + DDA_EPSILON) {
        state.voxel.z += state.step.z;
        state.tMaxVec.z += state.tDelta.z;
    }
}

// 获取 LOD DDA 当前的最小 t 值（在 LOD 空间中）
float lod_dda_get_min_t(LodDDAState state) {
    return min(min(state.tMaxVec.x, state.tMaxVec.y), state.tMaxVec.z);
}

// 检查 LOD 体素是否在有效范围内
bool lod_dda_in_bounds(LodDDAState state) {
    return !any(lessThan(state.voxel, ivec3(0))) && !any(greaterThanEqual(state.voxel, state.grid_size));
}
