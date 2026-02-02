// ==================== LOD 采样函数库 ====================
// 提供 LOD page_table 纹理的采样功能和层级 LOD 遍历
//
// 依赖:
//   - uniforms.glsl (提供 lod_page_table_0-3, u_atlas_size, u_block_size, data_atlas)
//   - aabb.glsl (提供 ray_aabb_intersection)
//   - dda.glsl (提供 DDA 遍历函数)
//   - texture_sampling.glsl (提供 VoxelData 和采样函数)
//   - ray_tracing.glsl (提供 RayHitResult 和 trace_ray)
//   - transform.glsl (提供坐标变换函数)
//
// LOD 级别:
//   0 = 1/4  分辨率 (lod_page_table_0)
//   1 = 1/16 分辨率 (lod_page_table_1)
//   2 = 1/64 分辨率 (lod_page_table_2)
//   3 = 1/128 分辨率 (lod_page_table_3)

// ==================== 常量 ====================

// LOD 除数数组（用于坐标缩放）
const int LOD_DIVISORS[4] = int[4](4, 16, 64, 128);

// LOD 距离阈值（世界空间距离）
// 小于该阈值时，需要细化到下一级 LOD
// LOD 3 (1/128): 距离 > 2.0 使用此级别
// LOD 2 (1/64):  距离 > 1.0 使用此级别
// LOD 1 (1/16):  距离 > 0.5 使用此级别
// LOD 0 (1/4):   距离 > 0.2 使用此级别
// 否则使用主 page_table
const float LOD_DISTANCE_THRESHOLDS[4] = float[4](0.2, 0.5, 1.0, 2.0);

// 层级 LOD DDA 最大步数
const int MAX_LOD_DDA_STEPS = 64;

// ==================== LOD 采样函数 ====================

// 从指定的 LOD page_table 获取 block_ptr
// lod_coord: LOD 纹理空间中的坐标
// lod_level: 0-3 对应 lod_page_table_0-3
// 返回: block_ptr 值（0 = 空，>0 = 有数据）
uint sample_lod_page_table(ivec3 lod_coord, int lod_level) {
    if (lod_level == 0) {
        return texelFetch(lod_page_table_0, lod_coord, 0).r;
    } else if (lod_level == 1) {
        return texelFetch(lod_page_table_1, lod_coord, 0).r;
    } else if (lod_level == 2) {
        return texelFetch(lod_page_table_2, lod_coord, 0).r;
    } else if (lod_level == 3) {
        return texelFetch(lod_page_table_3, lod_coord, 0).r;
    }
    return 0u;
}

// 将主 page_table 坐标转换为 LOD 坐标
// voxel_coord: 主 page_table 空间中的坐标
// lod_level: LOD 级别 (0-3)
// 返回: LOD 纹理空间中的坐标
ivec3 voxel_to_lod_coord(ivec3 voxel_coord, int lod_level) {
    int divisor = LOD_DIVISORS[clamp(lod_level, 0, 3)];
    return voxel_coord / divisor;
}

// 获取指定 LOD 级别的 block_ptr（使用主 page_table 坐标）
// voxel_coord: 主 page_table 空间中的坐标
// lod_level: LOD 级别 (0-3)
// 返回: block_ptr 值
uint get_lod_page_table_value(ivec3 voxel_coord, int lod_level) {
    ivec3 lod_coord = voxel_to_lod_coord(voxel_coord, lod_level);
    return sample_lod_page_table(lod_coord, lod_level);
}

// 从 LOD page_table 采样 voxel 数据
// voxel_coord: 主 page_table 空间中的坐标
// lod_level: LOD 级别 (0-3)
// hit_pos: 射线击中位置
// ray_dir: 射线方向
// 返回: VoxelData 结构体
VoxelData sample_lod_voxel_data(ivec3 voxel_coord, int lod_level, vec3 hit_pos, vec3 ray_dir) {
    VoxelData data;
    data.box_min = vec3(voxel_coord);
    data.hit_pos = hit_pos;
    data.ray_dir = ray_dir;
    data.voxel_coord = voxel_coord;

    // 获取 LOD page_table 中的 block_ptr
    uint block_ptr = get_lod_page_table_value(voxel_coord, lod_level);
    
    // 如果 block_ptr 为 0，表示该体素为空
    if (block_ptr == 0u) {
        data.block_origin = ivec3(-1);  // 标记为无效
        for (int i = 0; i < 8; i++) {
            data.sdf[i] = 1.0;  // 填充为"外部"值
        }
        return data;
    }
    
    int phys = int(block_ptr) - 1;
    int blocks_per_axis = int(u_atlas_size) / int(u_block_size);
    int blocks_per_slice = blocks_per_axis * blocks_per_axis;

    data.block_origin = ivec3(
        phys % blocks_per_axis,
        (phys / blocks_per_axis) % blocks_per_axis,
        phys / blocks_per_slice
    ) * int(u_block_size);

    // 8个角点偏移
    const ivec3 corners[8] = ivec3[8](
        ivec3(0,0,0), ivec3(1,0,0), ivec3(0,1,0), ivec3(1,1,0),
        ivec3(0,0,1), ivec3(1,0,1), ivec3(0,1,1), ivec3(1,1,1)
    );
    
    ivec3 base_offset = data.block_origin + ivec3(1, 1, 1);
    vec3 atlas_scale = 1.0 / vec3(u_atlas_size);
    for (int i = 0; i < 8; i++) {
        data.sdf[i] = textureLod(data_atlas, (vec3(base_offset + corners[i]) + 0.5) * atlas_scale, 0.0).r;
    }

    return data;
}

// 根据距离选择合适的 LOD 级别
// distance: 到相机的距离
// 返回: LOD 级别 (-1 = 使用主 page_table, 0-3 = 使用对应 LOD)
int select_lod_level(float distance) {
    // 可以根据项目需求调整这些阈值
    if (distance > 100.0) return 3;      // 1/128 分辨率
    if (distance > 50.0) return 2;       // 1/64 分辨率
    if (distance > 20.0) return 1;       // 1/16 分辨率
    if (distance > 10.0) return 0;       // 1/4 分辨率
    return -1;                           // 使用主 page_table
}

// 根据 LOD 级别获取 page_table 值（统一接口）
// voxel_coord: 主 page_table 空间中的坐标
// lod_level: LOD 级别 (-1 = 主 page_table, 0-3 = LOD 纹理)
// 返回: block_ptr 值
uint get_page_table_value_with_lod(ivec3 voxel_coord, int lod_level) {
    if (lod_level < 0 || lod_level > 3) {
        // 使用主 page_table
        return texelFetch(page_table, voxel_coord, 0).r;
    }
    return get_lod_page_table_value(voxel_coord, lod_level);
}

// 根据 LOD 级别采样 voxel 数据（统一接口）
// voxel_coord: 主 page_table 空间中的坐标
// lod_level: LOD 级别 (-1 = 主 page_table, 0-3 = LOD 纹理)
// hit_pos: 射线击中位置
// ray_dir: 射线方向
// 返回: VoxelData 结构体
VoxelData sample_voxel_data_with_lod(ivec3 voxel_coord, int lod_level, vec3 hit_pos, vec3 ray_dir) {
    if (lod_level < 0 || lod_level > 3) {
        // 使用主 page_table（调用 texture_sampling.glsl 中的函数）
        return sample_voxel_data(voxel_coord, hit_pos, ray_dir);
    }
    return sample_lod_voxel_data(voxel_coord, lod_level, hit_pos, ray_dir);
}

// ==================== 层级 LOD DDA 遍历 ====================

// 获取 LOD 纹理尺寸
ivec3 get_lod_texture_size(int lod_level) {
    int divisor = LOD_DIVISORS[clamp(lod_level, 0, 3)];
    return ivec3((ivec3(u_page_table_size) + divisor - 1) / divisor);
}

// 在指定 LOD 级别对特定体素进行完整的 ray tracing
// 注意: LOD 体素的尺寸是 divisor × divisor × divisor，
// 但 intersect_voxel_sdf 期望归一化到 [0,1] 的局部坐标
//
// 关键：射线方向也需要归一化到体素空间，否则 t 值单位不匹配！
// 原始空间: P(t) = O + t * D
// 归一化空间: P'(t) = (P - voxel_min) / voxel_size = O' + t * D'
// 其中 D' = D / voxel_size（方向也要缩放）
bool trace_lod_voxel(
    int lod_level,
    ivec3 lod_voxel_coord,      // LOD 空间坐标（不是主 page_table 坐标）
    vec3 local_ray_origin,
    vec3 local_ray_dir,
    float total_t_offset,
    inout RayHitResult result
) {
    int divisor = LOD_DIVISORS[clamp(lod_level, 0, 3)];
    float voxel_size = float(divisor);
    
    // LOD 体素在主 page_table 空间中的范围
    // lod_voxel_coord 是 LOD 空间坐标，需要乘以 divisor 得到主空间坐标
    vec3 voxel_min = vec3(lod_voxel_coord) * voxel_size;
    vec3 voxel_max = voxel_min + vec3(voxel_size);
    
    float t_enter, t_exit;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, voxel_min, voxel_max, t_enter, t_exit)) {
        return false;
    }
    
    float t_start = max(t_enter, 0.0);
    vec3 hit_pos = local_ray_origin + local_ray_dir * t_start;
    
    // 直接使用 LOD 坐标采样 page_table
    uint block_ptr = sample_lod_page_table(lod_voxel_coord, lod_level);
    if (block_ptr == 0u) {
        return false;
    }
    
    // 计算 block_origin
    int phys = int(block_ptr) - 1;
    int blocks_per_axis = int(u_atlas_size) / int(u_block_size);
    int blocks_per_slice = blocks_per_axis * blocks_per_axis;
    ivec3 block_origin = ivec3(
        phys % blocks_per_axis,
        (phys / blocks_per_axis) % blocks_per_axis,
        phys / blocks_per_slice
    ) * int(u_block_size);
    
    // 采样 8 个角点的 SDF 值（与主 page_table 完全一致的采样逻辑）
    const ivec3 corners[8] = ivec3[8](
        ivec3(0,0,0), ivec3(1,0,0), ivec3(0,1,0), ivec3(1,1,0),
        ivec3(0,0,1), ivec3(1,0,1), ivec3(0,1,1), ivec3(1,1,1)
    );
    
    float sdf[8];
    ivec3 base_offset = block_origin + ivec3(1, 1, 1);
    vec3 atlas_scale = 1.0 / vec3(u_atlas_size);
    for (int i = 0; i < 8; i++) {
        sdf[i] = textureLod(data_atlas, (vec3(base_offset + corners[i]) + 0.5) * atlas_scale, 0.0).r;
    }
    
    // 构建归一化的 VoxelData（体素在 [0,1] 空间）
    // 关键：射线方向也要除以 voxel_size，这样 t 值在原始空间中保持正确
    VoxelData normalized_data;
    normalized_data.box_min = vec3(0.0);
    normalized_data.hit_pos = (hit_pos - voxel_min) / voxel_size;
    normalized_data.ray_dir = local_ray_dir / voxel_size;  // 关键修复：方向也要归一化
    normalized_data.voxel_coord = lod_voxel_coord;
    normalized_data.block_origin = block_origin;
    for (int i = 0; i < 8; i++) {
        normalized_data.sdf[i] = sdf[i];
    }
    
    float sdf_t;
    vec3 local_normal;
    if (intersect_voxel_sdf(normalized_data, sdf_t, local_normal)) {
        // sdf_t 是归一化空间中的 t 值
        // 由于 ray_dir 也被归一化了，sdf_t 直接就是原始空间的 t 值，不需要乘以 voxel_size
        
        result.hit = true;
        
        // 使用原始射线方向计算击中位置（主 page_table 空间）
        vec3 local_hit_pos = local_ray_origin + local_ray_dir * (t_start + sdf_t);
        result.world_pos = transform_position_to_world(local_hit_pos);
        
        vec3 normalized_coord = local_hit_pos / vec3(u_page_table_size);
        result.tex_coord = normalized_coord * 2.0 - 1.0;
        
        // 计算体素局部击中位置（用于 SDF 插值）
        vec3 voxel_local_hit = (local_hit_pos - voxel_min) / voxel_size;
        voxel_local_hit = clamp(voxel_local_hit, vec3(0.0), vec3(1.0));
        result.sdf = trilinear_interpolate(voxel_local_hit, sdf);
        
        // 使用与主 page_table 相同的连续法线计算（Dual-Voxel 方法）
        // LOD 体素同样在 atlas 中存储了 4×4×4 的邻域数据
        // 传递 voxel_coord=ivec3(0) 表示我们在 block 内部视角看 [0,1] 范围的击中点
        local_normal = compute_continuous_normal_from_block(block_origin, voxel_local_hit, ivec3(0));
        
        result.normal = transform_normal_to_world(local_normal);
        
        vec3 abs_normal = abs(result.normal);
        vec3 up_vec = (abs_normal.x < abs_normal.y)
            ? ((abs_normal.x < abs_normal.z) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0))
            : ((abs_normal.y < abs_normal.z) ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
        result.tangent = normalize(cross(result.normal, up_vec));
        
        return true;
    }
    
    return false;
}

// ==================== 单级 LOD 光线追踪 ====================

// 在指定 LOD 级别执行完整的光线追踪
// 包含 DDA 遍历 + SDF 求交
// 参数:
//   lod_level: LOD 级别 (0-3, divisor = [4, 16, 64, 128])
//   ray_origin: 世界空间射线原点
//   ray_dir: 世界空间射线方向
// 返回: RayHitResult 包含击中信息
RayHitResult trace_ray_lod(int lod_level, vec3 ray_origin, vec3 ray_dir) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);
    
    // 将射线从世界空间变换到局部空间
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);
    
    // 获取 LOD 参数
    int divisor = LOD_DIVISORS[lod_level];
    float div_f = float(divisor);
    ivec3 lod_size = get_lod_texture_size(lod_level);
    
    // ==================== 包围盒加速结构 ====================
    // 使用 bounding_box_array 快速跳过大片空白区域
    // 注意：包围盒坐标是主 page_table 空间，需要转换到 LOD 空间
    float bbox_t_min, bbox_t_max;
    bool has_bbox_hit = ray_bounding_box_array_intersection(
        local_ray_origin, local_ray_dir,
        bbox_t_min, bbox_t_max
    );
    
    // 计算遍历起点（在主 page_table 空间）
    vec3 traversal_origin = local_ray_origin;
    if (has_bbox_hit && bbox_t_min > 0.0) {
        // 跳过空白区域，直接从包围盒开始
        traversal_origin = local_ray_origin + local_ray_dir * (bbox_t_min + DDA_EPSILON);
    }
    
    // 将射线变换到 LOD 空间
    // LOD 空间中，体素大小为 1，坐标范围 [0, lod_size]
    // 原点缩放：lod_origin = local_origin / divisor
    // 方向缩放：lod_dir = local_dir / divisor（保持 t 值不变）
    vec3 lod_ray_origin = traversal_origin / div_f;
    vec3 lod_ray_dir = local_ray_dir / div_f;
    
    // 使用通用 LOD DDA 初始化（现在起点和方向都在 LOD 空间）
    LodDDAState dda;
    if (!init_lod_dda(lod_ray_origin, lod_ray_dir, lod_size, dda)) {
        return result;
    }
    
    // DDA 遍历
    for (int i = 0; i < MAX_LOD_DDA_STEPS; i++) {
        // 边界检查
        if (!lod_dda_in_bounds(dda)) {
            break;
        }
        
        // 采样 LOD page_table
        uint block_ptr = sample_lod_page_table(dda.voxel, lod_level);
        
        if (block_ptr != 0u) {
            // 找到有数据的体素，进行 SDF 求交
            if (trace_lod_voxel(lod_level, dda.voxel, local_ray_origin, local_ray_dir, 0.0, result)) {
                return result;
            }
            // 求交失败，继续 DDA
        }
        
        // DDA 步进
        lod_dda_step(dda);
    }
    
    return result;
}

// ==================== 主要层级 LOD 遍历函数 ====================

// 层级 LOD 光线追踪
// 根据射线与包围盒的距离，直接选择合适的 LOD 级别
// 避免多次完整遍历造成的性能问题
//
// 优化策略:
// 1. 先用包围盒计算大致距离
// 2. 根据距离直接选择 LOD 级别
// 3. 如果选择的 LOD 没有击中，依次尝试更精细的 LOD
RayHitResult trace_ray_hierarchical_lod(vec3 ray_origin, vec3 ray_dir) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);
    
    // 将射线从世界空间变换到局部空间
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);
    
    // 检查射线是否与整体 AABB 相交
    vec3 local_min = vec3(0.0);
    vec3 local_max = vec3(u_page_table_size);
    
    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, local_min, local_max, tMin, tMax)) {
        return result;
    }
    
    // 使用包围盒快速估算距离
    float bbox_t_min, bbox_t_max;
    bool has_bbox = ray_bounding_box_array_intersection(local_ray_origin, local_ray_dir, bbox_t_min, bbox_t_max);
    
    // 估算距离（使用包围盒或整体边界）
    float estimated_distance = has_bbox ? max(bbox_t_min, 0.0) : max(tMin, 0.0);
    
    // 根据估算距离选择起始 LOD 级别
    int start_lod = -1;  // -1 表示使用主 page_table
    for (int lod = 3; lod >= 0; lod--) {
        if (estimated_distance > LOD_DISTANCE_THRESHOLDS[lod]) {
            start_lod = lod;
            break;
        }
    }
    
    // 从选定的 LOD 开始尝试，如果没击中则降级到更精细的 LOD
    for (int lod = start_lod; lod >= 0; lod--) {
        RayHitResult lod_result = trace_ray_lod(lod, ray_origin, ray_dir);
        if (lod_result.hit) {
            // 验证距离是否适合当前 LOD
            float actual_distance = length(lod_result.world_pos - ray_origin);
            if (actual_distance > LOD_DISTANCE_THRESHOLDS[lod]) {
                return lod_result;
            }
            // 距离太近，继续尝试更精细的 LOD
        }
    }
    
    // 距离过近，使用主 page_table（通过 sparse_index 加速）
    return trace_ray(ray_origin, ray_dir);
}

// 简化版层级 LOD 光线追踪
// 根据距离快速选择合适的 LOD 级别进行追踪
// 使用 trace_ray_lod 进行完整的 DDA + SDF 求交
RayHitResult trace_ray_with_lod_selection(vec3 ray_origin, vec3 ray_dir) {
    // 从最低分辨率开始检测
    for (int lod = 3; lod >= 0; lod--) {
        RayHitResult result = trace_ray_lod(lod, ray_origin, ray_dir);
        
        if (result.hit) {
            // 计算击中点到相机的距离
            float distance = length(result.world_pos - ray_origin);
            
            // 根据距离判断是否使用当前 LOD 级别
            if (distance > LOD_DISTANCE_THRESHOLDS[lod]) {
                return result;
            }
            // 距离太近，需要更精细的 LOD
        }
    }
    
    // 所有 LOD 都太粗或没击中，使用主 page_table（通过 sparse_index 加速）
    return trace_ray(ray_origin, ray_dir);
}
