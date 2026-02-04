// ==================== LOD 函数库 ====================
// 提供 LOD page_table 多级别采样能力和层级 LOD 追踪
//
// 依赖:
//   - uniforms.glsl (提供 lod_page_table_0-3, u_atlas_size, u_block_size, data_atlas)
//   - bbox.glsl (提供包围盒访问和世界空间变换函数)
//   - aabb.glsl (提供 ray_aabb_intersection)
//   - dda.glsl (提供 DDA 遍历算法)
//   - texture_sampling.glsl (提供 VoxelData, block_ptr_to_origin, sample_block_sdf)
//   - ray_tracing.glsl (提供 RayHitResult 和 trace_ray)
//   - transform.glsl (提供坐标变换函数)
//
// 新的求交流程：
//   1. 在世界空间与所有变换后的包围盒求交
//   2. 如果命中，使用包围盒的 offset 和 scale 将射线映射到 page_table 空间
//   3. 跳过空间加速结构，直接进行 LOD 追踪
//
// LOD 级别:
//   0 = 1/2  分辨率 (lod_page_table_0)
//   1 = 1/4  分辨率 (lod_page_table_1)
//   2 = 1/8  分辨率 (lod_page_table_2)
//   3 = 1/16 分辨率 (lod_page_table_3)

// ==================== 常量 ====================

// LOD 除数数组（对应各级缩放比）
const int LOD_DIVISORS[4] = int[4](2, 4, 8, 16);

// LOD 距离阈值宏（从 matrix_buffer 读取，运行时可调）
#define LOD_DISTANCE_THRESHOLDS(i) (i == 0 ? u_lod_distance_0 : (i == 1 ? u_lod_distance_1 : (i == 2 ? u_lod_distance_2 : u_lod_distance_3)))

// 层级 LOD DDA 最大步数
const int MAX_LOD_DDA_STEPS = 512;

// ==================== LOD 采样函数 ====================

// 从指定级别 LOD page_table 读取 block_ptr
uint sample_lod_page_table(ivec3 lod_coord, int lod_level) {
    switch (lod_level) {
        case 0: return texelFetch(lod_page_table_0, lod_coord, 0).r;
        case 1: return texelFetch(lod_page_table_1, lod_coord, 0).r;
        case 2: return texelFetch(lod_page_table_2, lod_coord, 0).r;
        case 3: return texelFetch(lod_page_table_3, lod_coord, 0).r;
        default: return 0u;
    }
}

// 获取 LOD 纹理尺寸
ivec3 get_lod_texture_size(int lod_level) {
    int divisor = LOD_DIVISORS[clamp(lod_level, 0, 3)];
    return (ivec3(u_page_table_size) + divisor - 1) / divisor;
}

// 计算体素中心到相机的世界空间距离
float compute_voxel_center_distance(vec3 world_hit_pos, int lod_level, vec3 camera_world_pos) {
    vec3 local_pos = transform_position_to_local(world_hit_pos);
    float div_f = float(LOD_DIVISORS[lod_level]);
    
    ivec3 lod_voxel_coord = ivec3(floor(local_pos / div_f));
    vec3 voxel_center_local = (vec3(lod_voxel_coord) + 0.5) * div_f;
    vec3 voxel_center_world = transform_position_to_world(voxel_center_local);
    
    return length(voxel_center_world - camera_world_pos);
}

// ==================== LOD 体素追踪 ====================

// 对指定 LOD 级别的单个体素进行 SDF 求交
bool trace_lod_voxel(
    int lod_level,
    ivec3 lod_voxel_coord,
    vec3 local_ray_origin,
    vec3 local_ray_dir,
    inout RayHitResult result
) {
    float voxel_size = float(LOD_DIVISORS[lod_level]);
    
    // LOD 体素在 page_table 空间中的范围
    vec3 voxel_min = vec3(lod_voxel_coord) * voxel_size;
    vec3 voxel_max = voxel_min + vec3(voxel_size);
    
    float t_enter, t_exit;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, voxel_min, voxel_max, t_enter, t_exit)) {
        return false;
    }
    
    float t_start = max(t_enter, 0.0);
    vec3 hit_pos = local_ray_origin + local_ray_dir * t_start;
    
    // 采样 page_table
    uint block_ptr = sample_lod_page_table(lod_voxel_coord, lod_level);
    if (block_ptr == 0u) return false;
    
    // 获取 block 数据（使用 texture_sampling.glsl 的工具函数）
    ivec3 block_origin = block_ptr_to_origin(block_ptr);
    float sdf[8];
    sample_block_sdf(block_origin, sdf);
    
    // 构建归一化 VoxelData（体素空间 [0,1]）
    VoxelData normalized_data;
    normalized_data.box_min = vec3(0.0);
    normalized_data.hit_pos = (hit_pos - voxel_min) / voxel_size;
    normalized_data.ray_dir = local_ray_dir / voxel_size;  // 方向也要归一化
    normalized_data.voxel_coord = lod_voxel_coord;
    normalized_data.block_origin = block_origin;
    for (int i = 0; i < 8; i++) normalized_data.sdf[i] = sdf[i];
    
    float sdf_t;
    vec3 local_normal;
    if (!intersect_voxel_sdf(normalized_data, sdf_t, local_normal)) {
        return false;
    }
    
    // 填充结果
    result.hit = true;
    vec3 local_hit_pos = local_ray_origin + local_ray_dir * (t_start + sdf_t);
    result.world_pos = transform_position_to_world(local_hit_pos);
    result.tex_coord = local_hit_pos / vec3(u_page_table_size) * 2.0 - 1.0;
    
    vec3 voxel_local_hit = clamp((local_hit_pos - voxel_min) / voxel_size, vec3(0.0), vec3(1.0));
    result.sdf = trilinear_interpolate(voxel_local_hit, sdf);
    
    // 法线已由 intersect_voxel_sdf 根据 USE_SMOOTH_NORMAL 计算
    result.normal = transform_normal_to_world(local_normal);
    
    // 计算切线
    vec3 abs_normal = abs(result.normal);
    vec3 up_vec = (abs_normal.x < abs_normal.y)
        ? ((abs_normal.x < abs_normal.z) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0))
        : ((abs_normal.y < abs_normal.z) ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
    result.tangent = normalize(cross(result.normal, up_vec));
    
    return true;
}

// ==================== LOD 光线追踪（内部实现）====================

// 初始化空的 RayHitResult
RayHitResult create_empty_hit_result() {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);
    return result;
}

// 简化的 LOD DDA 追踪
// 直接在 LOD 空间进行 DDA，减少坐标转换
RayHitResult trace_ray_lod_bounded(
    int lod_level, 
    vec3 local_ray_origin,
    vec3 local_ray_dir,
    vec3 bbox_min,
    vec3 bbox_max
) {
    RayHitResult result = create_empty_hit_result();
    
    float div_f = float(LOD_DIVISORS[lod_level]);
    float inv_div = 1.0 / div_f;
    
    // 计算射线与包围盒的交点
    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, bbox_min, bbox_max, tMin, tMax)) {
        return result;
    }
    
    // 确定起始位置
    float t_start = max(tMin, 0.0) + DDA_EPSILON;
    if (t_start >= tMax) return result;
    
    vec3 pos = local_ray_origin + local_ray_dir * t_start;
    
    // 转换到 LOD 空间
    vec3 lod_pos = pos * inv_div;
    vec3 lod_dir = local_ray_dir;  // 方向不需要缩放，只需要符号
    
    // DDA 初始化
    ivec3 voxel = ivec3(floor(lod_pos));
    ivec3 step = ivec3(sign(lod_dir));
    vec3 inv_dir = 1.0 / max(abs(lod_dir), vec3(1e-10));
    
    // 计算到下一个体素边界的 t 值（在原始空间）
    vec3 next_boundary = (vec3(voxel + max(step, ivec3(0)))) * div_f;
    vec3 tMaxVec = (next_boundary - pos) * inv_dir * vec3(step);
    tMaxVec = max(tMaxVec, vec3(0.0));
    vec3 tDelta = div_f * inv_dir;
    
    // 边界（LOD 空间）
    ivec3 voxel_min = ivec3(floor(bbox_min * inv_div));
    ivec3 voxel_max = ivec3(ceil(bbox_max * inv_div));
    
    // DDA 遍历
    for (int i = 0; i < MAX_LOD_DDA_STEPS; i++) {
        // 边界检查
        if (any(lessThan(voxel, voxel_min)) || any(greaterThanEqual(voxel, voxel_max))) {
            break;
        }
        
        // 检查体素
        if (sample_lod_page_table(voxel, lod_level) != 0u) {
            if (trace_lod_voxel(lod_level, voxel, local_ray_origin, local_ray_dir, result)) {
                // 验证击中点在包围盒内
                vec3 hit_local = transform_position_to_local(result.world_pos);
                if (all(greaterThanEqual(hit_local, bbox_min - vec3(0.5))) &&
                    all(lessThanEqual(hit_local, bbox_max + vec3(0.5)))) {
                    return result;
                }
                result.hit = false;
            }
        }
        
        // DDA 步进：选择最小的 t 方向
        if (tMaxVec.x <= tMaxVec.y && tMaxVec.x <= tMaxVec.z) {
            if (tMaxVec.x > tMax - t_start) break;
            voxel.x += step.x;
            tMaxVec.x += tDelta.x;
        } else if (tMaxVec.y <= tMaxVec.z) {
            if (tMaxVec.y > tMax - t_start) break;
            voxel.y += step.y;
            tMaxVec.y += tDelta.y;
        } else {
            if (tMaxVec.z > tMax - t_start) break;
            voxel.z += step.z;
            tMaxVec.z += tDelta.z;
        }
    }
    
    return result;
}

// 无边界限制的 LOD 光线追踪（保留用于兼容）
RayHitResult trace_ray_lod_internal(
    int lod_level, 
    vec3 local_ray_origin,
    vec3 local_ray_dir
) {
    // 使用整个 page_table 作为边界
    return trace_ray_lod_bounded(
        lod_level, 
        local_ray_origin, 
        local_ray_dir,
        vec3(0.0),
        vec3(u_page_table_size)
    );
}

// ==================== 公开接口 ====================

// 对指定 LOD 级别执行光线追踪
RayHitResult trace_ray_lod(int lod_level, vec3 ray_origin, vec3 ray_dir) {
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);
    return trace_ray_lod_internal(lod_level, local_ray_origin, local_ray_dir);
}

// ==================== 包围盒队列结构 ====================
// 用于存储被射线击中的包围盒，并按 t_min 排序

// 队列条目结构
struct BBoxHitEntry {
    uint bbox_index;    // 包围盒索引
    float t_min;        // 射线进入点的 t 值
};

// 队列最大容量
const int BBOX_QUEUE_MAX_SIZE = 16;

// 收集并排序所有被射线击中的包围盒
int bbox_collect_and_sort_hits(
    vec3 ray_origin,
    vec3 ray_dir,
    out BBoxHitEntry queue[BBOX_QUEUE_MAX_SIZE]
) {
    uint bbox_count = bbox_get_valid_count();
    int queue_size = 0;
    
    for (uint i = 0u; i < bbox_count; i++) {
        vec3 world_min, world_max;
        bbox_get_world_bounds(i, world_min, world_max);
        
        if (any(greaterThanEqual(world_min, world_max))) continue;
        
        float t_min, t_max;
        if (ray_aabb_intersection(ray_origin, ray_dir, world_min, world_max, t_min, t_max)) {
            if (t_max <= 0.0) continue;
            if (t_min < 0.0) t_min = 0.0;
            
            // 插入排序
            int pos = queue_size;
            for (int j = 0; j < queue_size; j++) {
                if (t_min < queue[j].t_min) { pos = j; break; }
            }
            
            // 后移并插入
            for (int j = min(queue_size, BBOX_QUEUE_MAX_SIZE - 1); j > pos; j--) {
                queue[j] = queue[j - 1];
            }
            
            if (pos < BBOX_QUEUE_MAX_SIZE) {
                queue[pos].bbox_index = i;
                queue[pos].t_min = t_min;
                if (queue_size < BBOX_QUEUE_MAX_SIZE) queue_size++;
            }
        }
    }
    
    return queue_size;
}

// 对单个包围盒执行追踪（简化版，只做一次全精度追踪）
bool trace_single_bbox(
    vec3 ray_origin,
    vec3 ray_dir,
    uint bbox_index,
    float bbox_t_min,
    inout RayHitResult result
) {
    // 获取包围盒边界
    vec3 bb_min = bbox_get_min(bbox_index);
    vec3 bb_max = bbox_get_max(bbox_index);
    
    // 计算入口点
    vec3 entry_pos = ray_origin;
    if (bbox_t_min > 0.0) {
        entry_pos = ray_origin + ray_dir * (bbox_t_min + 0.001);
    }
    
    // 变换射线到 page_table 空间
    vec3 local_origin, local_dir;
    bbox_transform_ray_to_page_table(entry_pos, ray_dir, bbox_index, local_origin, local_dir);
    
    // 直接使用全精度追踪（跳过 LOD 简化流程）
    RayHitResult hit = trace_ray_bounded(ray_origin, ray_dir, local_origin, local_dir, bb_min, bb_max);
    
    if (hit.hit) {
        result = hit;
        return true;
    }
    
    return false;
}

// 层级 LOD 光线追踪
// 流程：收集包围盒 -> 按距离排序 -> 逐个求交 -> 找到最近击中返回
RayHitResult trace_ray_hierarchical_lod(vec3 ray_origin, vec3 ray_dir) {
    RayHitResult result = create_empty_hit_result();
    
    // 收集并排序包围盒
    BBoxHitEntry queue[BBOX_QUEUE_MAX_SIZE];
    int queue_size = bbox_collect_and_sort_hits(ray_origin, ray_dir, queue);
    
    if (queue_size == 0) return result;
    
    // 按距离顺序求交，找到第一个有效击中即返回
    for (int i = 0; i < queue_size; i++) {
        // 已找到击中且后续包围盒更远，提前退出
        if (result.hit && queue[i].t_min > length(result.world_pos - ray_origin)) {
            break;
        }
        
        RayHitResult hit;
        if (trace_single_bbox(ray_origin, ray_dir, queue[i].bbox_index, queue[i].t_min, hit)) {
            if (!result.hit || length(hit.world_pos - ray_origin) < length(result.world_pos - ray_origin)) {
                result = hit;
            }
        }
    }
    
    return result;
}

