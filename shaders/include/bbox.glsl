// ==================== 包围盒函数库 ====================
//
// 提供 bounding_box_array 数据结构的访问和解析函数
// 
// 依赖: 
//   - uniforms.glsl (提供 bounding_box_array 缓冲区定义)
//   - transform.glsl (提供 transform_position_to_world/local 等函数)
//   - aabb.glsl (提供 ray_aabb_intersection)
//
// bbox_buffer 布局 (48 bytes per bbox):
//   - min (ivec4, 16 bytes): (bb_min.x, bb_min.y, bb_min.z, scale.x as float bits)
//   - max (ivec4, 16 bytes): (bb_max.x, bb_max.y, bb_max.z, scale.y as float bits)
//   - transform (ivec4, 16 bytes): (offset.x, offset.y, offset.z, scale.z as float bits)
//
// 注意: w 分量使用 intBitsToFloat() 转换为浮点数

// ==================== 结构体定义 ====================

// 包围盒数据结构
struct BBoxData {
    vec3 bb_min;        // 包围盒最小点
    vec3 bb_max;        // 包围盒最大点
    vec3 offset;        // Clip Box Local 偏移量
    vec3 scale;         // Clip Box Local 缩放
};

// ==================== 常量定义 ====================

// 每个 bbox 占用的 ivec4 数量
const uint BBOX_IVEC4_COUNT = 3u;

// 最大处理的包围盒数量（避免性能问题）
const uint MAX_BBOX_COUNT = 16u;

// ==================== 访问函数 ====================

// 获取包围盒数量
uint bbox_get_count() {
    return bounding_box_array.bbox_count;
}

// 获取有效的包围盒数量（限制最大值）
uint bbox_get_valid_count() {
    return min(bounding_box_array.bbox_count, MAX_BBOX_COUNT);
}

// 计算指定索引的 bbox 在 bbox_data 数组中的基础索引
uint bbox_get_base_index(uint bbox_index) {
    return bbox_index * BBOX_IVEC4_COUNT;
}

// 获取指定索引的包围盒最小点
vec3 bbox_get_min(uint bbox_index) {
    uint base_idx = bbox_get_base_index(bbox_index);
    return vec3(bounding_box_array.bbox_data[base_idx].xyz);
}

// 获取指定索引的包围盒最大点
vec3 bbox_get_max(uint bbox_index) {
    uint base_idx = bbox_get_base_index(bbox_index);
    return vec3(bounding_box_array.bbox_data[base_idx + 1u].xyz);
}

// 获取指定索引的 Clip Box Local 偏移量
vec3 bbox_get_offset(uint bbox_index) {
    uint base_idx = bbox_get_base_index(bbox_index);
    ivec4 transform = bounding_box_array.bbox_data[base_idx + 2u];
    return vec3(
        intBitsToFloat(transform.x),
        intBitsToFloat(transform.y),
        intBitsToFloat(transform.z)
    );
}

// 获取指定索引的 Clip Box Local 缩放
vec3 bbox_get_scale(uint bbox_index) {
    uint base_idx = bbox_get_base_index(bbox_index);
    return vec3(
        intBitsToFloat(bounding_box_array.bbox_data[base_idx].w),      // scale.x from min.w
        intBitsToFloat(bounding_box_array.bbox_data[base_idx + 1u].w), // scale.y from max.w
        intBitsToFloat(bounding_box_array.bbox_data[base_idx + 2u].w)  // scale.z from transform.w
    );
}

// 获取完整的包围盒数据（一次性读取所有字段）
BBoxData bbox_get_data(uint bbox_index) {
    BBoxData data;
    uint base_idx = bbox_get_base_index(bbox_index);
    
    ivec4 min_data = bounding_box_array.bbox_data[base_idx];
    ivec4 max_data = bounding_box_array.bbox_data[base_idx + 1u];
    ivec4 transform_data = bounding_box_array.bbox_data[base_idx + 2u];
    
    data.bb_min = vec3(min_data.xyz);
    data.bb_max = vec3(max_data.xyz);
    
    data.offset = vec3(
        intBitsToFloat(transform_data.x),
        intBitsToFloat(transform_data.y),
        intBitsToFloat(transform_data.z)
    );
    
    data.scale = vec3(
        intBitsToFloat(min_data.w),
        intBitsToFloat(max_data.w),
        intBitsToFloat(transform_data.w)
    );
    
    return data;
}

// ==================== 验证函数 ====================

// 检查包围盒是否有效（min < max）
bool bbox_is_valid(uint bbox_index) {
    vec3 bb_min = bbox_get_min(bbox_index);
    vec3 bb_max = bbox_get_max(bbox_index);
    return all(lessThan(bb_min, bb_max));
}

// 检查包围盒数据是否有效
bool bbox_data_is_valid(BBoxData data) {
    return all(lessThan(data.bb_min, data.bb_max));
}

// ==================== 变换函数 ====================

// 应用 Clip Box Local 变换到点（缩放 + 偏移）
vec3 bbox_transform_point(vec3 point, BBoxData data) {
    return point * data.scale + data.offset;
}

// 应用 Clip Box Local 逆变换到点
vec3 bbox_inverse_transform_point(vec3 point, BBoxData data) {
    return (point - data.offset) / data.scale;
}

// 获取变换后的包围盒（应用缩放和偏移）
void bbox_get_transformed_bounds(BBoxData data, out vec3 out_min, out vec3 out_max) {
    out_min = data.bb_min * data.scale + data.offset;
    out_max = data.bb_max * data.scale + data.offset;
}

// ==================== 世界空间变换函数 ====================
// 这些函数用于将包围盒从 page_table 局部空间变换到世界空间
// 依赖 transform.glsl 中的 transform_position_to_world

// 获取包围盒在世界空间中的边界（考虑 clip box local 变换 + 世界变换）
// 注意：这里假设没有旋转，只有缩放和偏移
void bbox_get_world_bounds(uint bbox_index, out vec3 out_world_min, out vec3 out_world_max) {
    BBoxData data = bbox_get_data(bbox_index);
    
    // 先应用 clip box local 变换（在 page_table 空间内）
    vec3 local_min, local_max;
    bbox_get_transformed_bounds(data, local_min, local_max);
    
    // 然后变换到世界空间
    // 由于无旋转，min/max 直接变换即可
    out_world_min = transform_position_to_world(local_min);
    out_world_max = transform_position_to_world(local_max);
    
    // 确保 min < max（处理缩放为负的情况）
    vec3 temp_min = min(out_world_min, out_world_max);
    vec3 temp_max = max(out_world_min, out_world_max);
    out_world_min = temp_min;
    out_world_max = temp_max;
}

// 射线与世界空间包围盒数组求交
// 返回最近命中的包围盒索引和 t 值
// 如果没有命中返回 false
bool bbox_ray_world_intersection(
    vec3 world_ray_origin,
    vec3 world_ray_dir,
    out uint out_bbox_index,
    out float out_t_min,
    out float out_t_max
) {
    uint bbox_count = bbox_get_valid_count();
    if (bbox_count == 0u) return false;
    
    float closest_t_min = 1e30;
    float closest_t_max = -1e30;
    uint closest_bbox_index = 0u;
    bool any_hit = false;
    
    for (uint i = 0u; i < bbox_count; i++) {
        // 获取世界空间包围盒
        vec3 world_min, world_max;
        bbox_get_world_bounds(i, world_min, world_max);
        
        // 验证包围盒有效性
        if (any(greaterThanEqual(world_min, world_max))) continue;
        
        // 射线与 AABB 求交
        float t_min, t_max;
        if (ray_aabb_intersection(world_ray_origin, world_ray_dir, world_min, world_max, t_min, t_max)) {
            // 检查射线是否在包围盒内部（t_min < 0）
            if (t_min < 0.0) t_min = 0.0;
            
            if (t_min < closest_t_min) {
                closest_t_min = t_min;
                closest_t_max = t_max;
                closest_bbox_index = i;
                any_hit = true;
            }
        }
    }
    
    if (any_hit) {
        out_bbox_index = closest_bbox_index;
        out_t_min = closest_t_min;
        out_t_max = closest_t_max;
    }
    
    return any_hit;
}

// 使用包围盒的 transform 参数将世界空间点映射到 page_table 空间
// 这是 bbox_transform_point 的逆操作 + 世界到局部的变换
vec3 bbox_world_to_page_table(vec3 world_pos, uint bbox_index) {
    // 先从世界空间变换到 page_table 局部空间
    vec3 local_pos = transform_position_to_local(world_pos);
    
    // 再应用 clip box local 的逆变换
    BBoxData data = bbox_get_data(bbox_index);
    return bbox_inverse_transform_point(local_pos, data);
}

// 将世界空间射线变换到特定包围盒的 page_table 空间
// 考虑 clip box local 的 offset 和 scale
void bbox_transform_ray_to_page_table(
    vec3 world_ray_origin,
    vec3 world_ray_dir,
    uint bbox_index,
    out vec3 out_local_origin,
    out vec3 out_local_dir
) {
    BBoxData data = bbox_get_data(bbox_index);
    
    // 先从世界空间变换到 page_table 局部空间（使用标准的世界变换）
    vec3 local_origin = transform_position_to_local(world_ray_origin);
    vec3 local_dir = get_world_rotation_inverse() * world_ray_dir / u_world_scl;
    local_dir = normalize(local_dir);
    
    // 再应用 clip box local 的逆变换（逆缩放 + 逆偏移）
    // P_page = (P_local - offset) / scale
    out_local_origin = (local_origin - data.offset) / data.scale;
    out_local_dir = normalize(local_dir / data.scale);
}
