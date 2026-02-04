// Cache bust: 2026-01-28-02 - force recompile
// ==================== Debug 渲染函数库 ====================
// 
// 提供用于调试可视化的渲染函数
// 所有射线求交使用解析法，无循环迭代
// 世界变换参数直接从 uniforms.glsl 获取
//
// 依赖:
//   - uniforms.glsl (提供世界变换参数)
//   - transform.glsl (提供坐标变换函数)
//   - bbox.glsl (提供包围盒访问函数，用于 debug_wireframe_bbox_* 系列)
//   - aabb.glsl (提供射线-AABB求交)
//
// 函数索引：
// - debug_wireframe_cube(): 立方体线框渲染（局部空间）
// - debug_wireframe_cube_colored(): 带颜色的立方体线框
// - debug_wireframe_cube_transformed(ro, rd, thickness): 带世界变换的立方体线框
// - debug_wireframe_cube_transformed_colored(ro, rd, thickness, color): 带颜色的立方体线框
// - debug_wireframe_aabb(): AABB 线框渲染（局部空间）
// - debug_wireframe_aabb_transformed(): 带世界变换的 AABB 线框
// - debug_wireframe_bbox_world(bbox_index, ro, rd, thickness): 渲染世界空间包围盒（应用 clip box local transform）
// - debug_wireframe_bbox_local(bbox_index, ro, rd, thickness): 渲染原始包围盒（page_table 局部空间）
// - debug_page_table_grid_transformed(ro, rd, thickness): 显示 page_table 网格
// - debug_page_table_grid_transformed_colored(ro, rd, thickness, color): 带颜色的网格

// ==================== 常量 ====================
const float DEBUG_EPSILON = 1e-6;

// ==================== 辅助函数 ====================

// 射线与轴对齐有限圆柱的交点检测（沿X轴的边）
// edge_center: 边的中心点
// half_len: 边的半长度
// radius: 圆柱半径（线框粗细）
// 返回: 是否击中，t_hit为击中距离
bool _ray_edge_x(vec3 ro, vec3 rd, vec3 edge_center, float half_len, float radius, out float t_hit) {
    t_hit = 1e10;
    
    // 边沿X轴，在YZ平面上求解圆的交点
    float oy = ro.y - edge_center.y;
    float oz = ro.z - edge_center.z;
    float dy = rd.y;
    float dz = rd.z;
    
    // (oy + t*dy)² + (oz + t*dz)² = r²
    float a = dy * dy + dz * dz;
    if (a < DEBUG_EPSILON) return false;  // 射线平行于X轴
    
    float b = 2.0 * (oy * dy + oz * dz);
    float c = oy * oy + oz * oz - radius * radius;
    
    float disc = b * b - 4.0 * a * c;
    if (disc < 0.0) return false;
    
    float sqrt_disc = sqrt(disc);
    float inv_2a = 0.5 / a;
    float t0 = (-b - sqrt_disc) * inv_2a;
    float t1 = (-b + sqrt_disc) * inv_2a;
    
    // 检查较近的交点 t0
    if (t0 > DEBUG_EPSILON) {
        float x = ro.x + t0 * rd.x;
        if (abs(x - edge_center.x) <= half_len) {
            t_hit = t0;
            return true;
        }
    }
    // 检查较远的交点 t1
    if (t1 > DEBUG_EPSILON) {
        float x = ro.x + t1 * rd.x;
        if (abs(x - edge_center.x) <= half_len) {
            t_hit = t1;
            return true;
        }
    }
    return false;
}

// 射线与轴对齐有限圆柱的交点检测（沿Y轴的边）
bool _ray_edge_y(vec3 ro, vec3 rd, vec3 edge_center, float half_len, float radius, out float t_hit) {
    t_hit = 1e10;
    
    // 边沿Y轴，在XZ平面上求解圆的交点
    float ox = ro.x - edge_center.x;
    float oz = ro.z - edge_center.z;
    float dx = rd.x;
    float dz = rd.z;
    
    float a = dx * dx + dz * dz;
    if (a < DEBUG_EPSILON) return false;
    
    float b = 2.0 * (ox * dx + oz * dz);
    float c = ox * ox + oz * oz - radius * radius;
    
    float disc = b * b - 4.0 * a * c;
    if (disc < 0.0) return false;
    
    float sqrt_disc = sqrt(disc);
    float inv_2a = 0.5 / a;
    float t0 = (-b - sqrt_disc) * inv_2a;
    float t1 = (-b + sqrt_disc) * inv_2a;
    
    if (t0 > DEBUG_EPSILON) {
        float y = ro.y + t0 * rd.y;
        if (abs(y - edge_center.y) <= half_len) {
            t_hit = t0;
            return true;
        }
    }
    if (t1 > DEBUG_EPSILON) {
        float y = ro.y + t1 * rd.y;
        if (abs(y - edge_center.y) <= half_len) {
            t_hit = t1;
            return true;
        }
    }
    return false;
}

// 射线与轴对齐有限圆柱的交点检测（沿Z轴的边）
bool _ray_edge_z(vec3 ro, vec3 rd, vec3 edge_center, float half_len, float radius, out float t_hit) {
    t_hit = 1e10;
    
    // 边沿Z轴，在XY平面上求解圆的交点
    float ox = ro.x - edge_center.x;
    float oy = ro.y - edge_center.y;
    float dx = rd.x;
    float dy = rd.y;
    
    float a = dx * dx + dy * dy;
    if (a < DEBUG_EPSILON) return false;
    
    float b = 2.0 * (ox * dx + oy * dy);
    float c = ox * ox + oy * oy - radius * radius;
    
    float disc = b * b - 4.0 * a * c;
    if (disc < 0.0) return false;
    
    float sqrt_disc = sqrt(disc);
    float inv_2a = 0.5 / a;
    float t0 = (-b - sqrt_disc) * inv_2a;
    float t1 = (-b + sqrt_disc) * inv_2a;
    
    if (t0 > DEBUG_EPSILON) {
        float z = ro.z + t0 * rd.z;
        if (abs(z - edge_center.z) <= half_len) {
            t_hit = t0;
            return true;
        }
    }
    if (t1 > DEBUG_EPSILON) {
        float z = ro.z + t1 * rd.z;
        if (abs(z - edge_center.z) <= half_len) {
            t_hit = t1;
            return true;
        }
    }
    return false;
}

// ==================== 主要函数 ====================

// 立方体线框渲染
// center: 立方体中心点
// half_size: 中心点到面的距离（半边长）
// ro: 射线原点，rd: 射线方向，thickness: 线框粗细
// 返回: 1.0 = 击中线框, 0.0 = 未击中
float debug_wireframe_cube(vec3 center, float half_size, vec3 ro, vec3 rd, float thickness) {
    vec3 box_min = center - half_size;
    vec3 box_max = center + half_size;
    
    // 计算射线与包围盒的交点
    vec3 inv_rd = 1.0 / rd;
    vec3 t0 = (box_min - ro) * inv_rd;
    vec3 t1 = (box_max - ro) * inv_rd;
    vec3 tmin_v = min(t0, t1);
    vec3 tmax_v = max(t0, t1);
    float t_enter = max(max(tmin_v.x, tmin_v.y), tmin_v.z);
    float t_exit = min(min(tmax_v.x, tmax_v.y), tmax_v.z);
    
    if (t_exit < t_enter || t_exit < 0.0) return 0.0;
    t_enter = max(t_enter, 0.0);
    
    // 检查6个面的交点是否接近边框
    for (int axis = 0; axis < 3; axis++) {
        if (abs(rd[axis]) > DEBUG_EPSILON) {
            // 检查两个面：min面和max面
            for (int face = 0; face < 2; face++) {
                float plane_coord = (face == 0) ? box_min[axis] : box_max[axis];
                float t = (plane_coord - ro[axis]) * inv_rd[axis];
                
                if (t >= t_enter && t <= t_exit) {
                    vec3 p = ro + rd * t;
                    
                    // 检查交点是否接近立方体边界（在其他两个轴上）
                    for (int other_axis = 0; other_axis < 3; other_axis++) {
                        if (other_axis != axis) {
                            float dist_to_edge = min(abs(p[other_axis] - box_min[other_axis]), 
                                                   abs(p[other_axis] - box_max[other_axis]));
                            if (dist_to_edge < thickness && 
                                p[other_axis] >= box_min[other_axis] && 
                                p[other_axis] <= box_max[other_axis]) {
                                return 1.0;
                            }
                        }
                    }
                }
            }
        }
    }
    
    return 0.0;
}

// 带颜色的立方体线框渲染（返回颜色，alpha表示是否击中）
vec4 debug_wireframe_cube_colored(vec3 center, float half_size, vec3 ro, vec3 rd, float thickness, vec3 color) {
    float hit = debug_wireframe_cube(center, half_size, ro, rd, thickness);
    return vec4(color, hit);
}

// ==================== 世界变换线框渲染 ====================

// 带世界变换的立方体线框渲染
// thickness: 线框粗细（世界空间，恒定值，不随变换改变）
// 返回: 1.0 = 击中线框, 0.0 = 未击中
float debug_wireframe_cube_transformed(vec3 ray_origin, vec3 ray_dir, float thickness) {
    // 将射线变换到局部坐标系
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);
    
    // 计算局部空间的等效粗细（保持世界空间粗细恒定）
    float avg_scale = pow(u_world_scl.x * u_world_scl.y * u_world_scl.z, 1.0 / 3.0);
    float local_thickness = thickness / avg_scale;
    
    // 在局部空间渲染单位立方体线框 (中心在 page_table_size/2)
    vec3 local_center = vec3(u_page_table_size) * 0.5;
    vec3 local_half_size = vec3(u_page_table_size) * 0.5;
    
    return debug_wireframe_cube(local_center, local_half_size.x, local_ray_origin, local_ray_dir, local_thickness);
}

// 带颜色的世界变换立方体线框渲染
vec4 debug_wireframe_cube_transformed_colored(vec3 ray_origin, vec3 ray_dir, float thickness, vec3 color) {
    float hit = debug_wireframe_cube_transformed(ray_origin, ray_dir, thickness);
    return vec4(color, hit);
}

// ==================== AABB 线框渲染（使用 min/max 边界）====================

// AABB 线框渲染（局部空间，使用 min/max 边界）
// box_min, box_max: AABB 的最小和最大角点
// ro: 射线原点，rd: 射线方向，thickness: 线框粗细
// 返回: 1.0 = 击中线框, 0.0 = 未击中
float debug_wireframe_aabb(vec3 box_min, vec3 box_max, vec3 ro, vec3 rd, float thickness) {
    // 计算射线与包围盒的交点
    vec3 inv_rd = 1.0 / rd;
    vec3 t0 = (box_min - ro) * inv_rd;
    vec3 t1 = (box_max - ro) * inv_rd;
    vec3 tmin_v = min(t0, t1);
    vec3 tmax_v = max(t0, t1);
    float t_enter = max(max(tmin_v.x, tmin_v.y), tmin_v.z);
    float t_exit = min(min(tmax_v.x, tmax_v.y), tmax_v.z);
    
    if (t_exit < t_enter || t_exit < 0.0) return 0.0;
    t_enter = max(t_enter, 0.0);
    
    // 检查6个面的交点是否接近边框
    for (int axis = 0; axis < 3; axis++) {
        if (abs(rd[axis]) > DEBUG_EPSILON) {
            // 检查两个面：min面和max面
            for (int face = 0; face < 2; face++) {
                float plane_coord = (face == 0) ? box_min[axis] : box_max[axis];
                float t = (plane_coord - ro[axis]) * inv_rd[axis];
                
                if (t >= t_enter && t <= t_exit) {
                    vec3 p = ro + rd * t;
                    
                    // 检查交点是否接近立方体边界（在其他两个轴上）
                    for (int other_axis = 0; other_axis < 3; other_axis++) {
                        if (other_axis != axis) {
                            float dist_to_edge = min(abs(p[other_axis] - box_min[other_axis]), 
                                                   abs(p[other_axis] - box_max[other_axis]));
                            if (dist_to_edge < thickness && 
                                p[other_axis] >= box_min[other_axis] && 
                                p[other_axis] <= box_max[other_axis]) {
                                return 1.0;
                            }
                        }
                    }
                }
            }
        }
    }
    
    return 0.0;
}

// 带颜色的 AABB 线框渲染
vec4 debug_wireframe_aabb_colored(vec3 box_min, vec3 box_max, vec3 ro, vec3 rd, float thickness, vec3 color) {
    float hit = debug_wireframe_aabb(box_min, box_max, ro, rd, thickness);
    return vec4(color, hit);
}

// 带世界变换的 AABB 线框渲染
// box_min, box_max: page_table 局部空间中的 AABB 边界（voxel_coord 格式）
// ray_origin, ray_dir: 世界空间射线
// thickness: 线框粗细（世界空间）
// 返回: 1.0 = 击中线框, 0.0 = 未击中
float debug_wireframe_aabb_transformed(vec3 box_min, vec3 box_max, vec3 ray_origin, vec3 ray_dir, float thickness) {
    // 将射线变换到局部坐标系
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);
    
    // 计算局部空间的等效粗细（保持世界空间粗细恒定）
    float avg_scale = pow(u_world_scl.x * u_world_scl.y * u_world_scl.z, 1.0 / 3.0);
    float local_thickness = thickness / avg_scale;
    
    // 在局部空间渲染 AABB 线框
    return debug_wireframe_aabb(box_min, box_max, local_ray_origin, local_ray_dir, local_thickness);
}

// 带颜色的世界变换 AABB 线框渲染
vec4 debug_wireframe_aabb_transformed_colored(vec3 box_min, vec3 box_max, vec3 ray_origin, vec3 ray_dir, float thickness, vec3 color) {
    float hit = debug_wireframe_aabb_transformed(box_min, box_max, ray_origin, ray_dir, thickness);
    return vec4(color, hit);
}

// ==================== BBox Buffer 渲染（带 transform）====================
// 这些函数使用 bbox.glsl 中的访问函数，考虑完整的 (min, max, transform) 结构

// 渲染指定索引的包围盒（应用 clip box local transform 后在世界空间渲染）
// bbox_index: 包围盒索引
// ray_origin, ray_dir: 世界空间射线
// thickness: 线框粗细（世界空间）
// 返回: 1.0 = 击中线框, 0.0 = 未击中
float debug_wireframe_bbox_world(uint bbox_index, vec3 ray_origin, vec3 ray_dir, float thickness) {
    // 获取包围盒在世界空间中的边界（已应用 clip box local transform + 世界变换）
    vec3 world_min, world_max;
    bbox_get_world_bounds(bbox_index, world_min, world_max);
    
    // 验证包围盒有效性
    if (any(greaterThanEqual(world_min, world_max))) {
        return 0.0;
    }
    
    // 直接在世界空间渲染（不需要额外变换，因为 bbox_get_world_bounds 已经处理了）
    return debug_wireframe_aabb(world_min, world_max, ray_origin, ray_dir, thickness);
}

// 带颜色的世界空间包围盒渲染
vec4 debug_wireframe_bbox_world_colored(uint bbox_index, vec3 ray_origin, vec3 ray_dir, float thickness, vec3 color) {
    float hit = debug_wireframe_bbox_world(bbox_index, ray_origin, ray_dir, thickness);
    return vec4(color, hit);
}

// 渲染指定索引的包围盒（仅在 page_table 局部空间，不应用 clip box local transform）
// 用于调试原始的 compute shader 生成的包围盒
float debug_wireframe_bbox_local(uint bbox_index, vec3 ray_origin, vec3 ray_dir, float thickness) {
    vec3 bb_min = bbox_get_min(bbox_index);
    vec3 bb_max = bbox_get_max(bbox_index);
    
    // 验证包围盒有效性
    if (any(greaterThanEqual(bb_min, bb_max))) {
        return 0.0;
    }
    
    // 使用标准的 page_table 局部空间变换
    return debug_wireframe_aabb_transformed(bb_min, bb_max, ray_origin, ray_dir, thickness);
}

// 带颜色的局部空间包围盒渲染
vec4 debug_wireframe_bbox_local_colored(uint bbox_index, vec3 ray_origin, vec3 ray_dir, float thickness, vec3 color) {
    float hit = debug_wireframe_bbox_local(bbox_index, ray_origin, ray_dir, thickness);
    return vec4(color, hit);
}

// ==================== Page Table 网格渲染 ====================

// 计算射线与整数平面的交点 t 值（向量化）
// 返回射线与 plane_coord 处平面的 t 值
// axis: 0=X, 1=Y, 2=Z
float _ray_plane_t(vec3 ro, vec3 inv_rd, int axis, float plane_coord) {
    return (plane_coord - ro[axis]) * inv_rd[axis];
}

// 检查射线与整数平面交点处是否命中网格线
// 在交点处，检查另外两个坐标是否接近整数
bool _check_plane_intersection(vec3 ro, vec3 rd, vec3 inv_rd, int axis, float plane_coord, 
                                float t_enter, float t_exit, vec3 grid_size, float thickness) {
    float t = _ray_plane_t(ro, inv_rd, axis, plane_coord);
    if (t < t_enter || t > t_exit) return false;
    
    vec3 p = ro + rd * t;
    
    // 检查另外两个轴的坐标是否接近整数（形成网格线）
    vec3 d = abs(fract(p + 0.5) - 0.5);
    
    // 根据当前轴，检查另外两个轴
    if (axis == 0) {
        // X平面，检查 Y 或 Z 是否接近整数
        if (d.y < thickness && p.z >= 0.0 && p.z <= grid_size.z) return true;
        if (d.z < thickness && p.y >= 0.0 && p.y <= grid_size.y) return true;
    } else if (axis == 1) {
        // Y平面，检查 X 或 Z 是否接近整数
        if (d.x < thickness && p.z >= 0.0 && p.z <= grid_size.z) return true;
        if (d.z < thickness && p.x >= 0.0 && p.x <= grid_size.x) return true;
    } else {
        // Z平面，检查 X 或 Y 是否接近整数
        if (d.x < thickness && p.y >= 0.0 && p.y <= grid_size.y) return true;
        if (d.y < thickness && p.x >= 0.0 && p.x <= grid_size.x) return true;
    }
    return false;
}

// 显示 page_table 网格（使用射线-平面向量求交 + 包围盒裁剪）
// thickness: 线框粗细（世界空间，恒定值）
// 返回: 1.0 = 击中网格线, 0.0 = 未击中
float debug_page_table_grid_transformed(vec3 ray_origin, vec3 ray_dir, float thickness) {
    // 将射线变换到局部坐标系
    vec3 ro = ray_origin;
    vec3 rd = ray_dir;
    transform_ray_to_local(ro, rd);
    
    // 计算局部空间的等效粗细（保持世界空间粗细恒定）
    float avg_scale = pow(u_world_scl.x * u_world_scl.y * u_world_scl.z, 1.0 / 3.0);
    float local_thickness = thickness / avg_scale;
    
    // 使用最长边作为立方体映射基准
    float max_dim = float(u_page_table_max_dim);
    vec3 grid_size = vec3(u_page_table_size);
    vec3 grid_min = vec3(0.0);
    vec3 grid_max = vec3(max_dim);  // 使用立方体边界
    
    // 计算射线与包围盒的交点（用于裁剪）
    vec3 inv_rd = 1.0 / rd;
    vec3 t0 = (grid_min - ro) * inv_rd;
    vec3 t1 = (grid_max - ro) * inv_rd;
    vec3 tmin_v = min(t0, t1);
    vec3 tmax_v = max(t0, t1);
    float t_enter = max(max(tmin_v.x, tmin_v.y), tmin_v.z);
    float t_exit = min(min(tmax_v.x, tmax_v.y), tmax_v.z);
    
    if (t_exit < t_enter || t_exit < 0.0) return 0.0;
    t_enter = max(t_enter, 0.0);
    
    // 计算入口和出口点
    vec3 p_enter = ro + rd * t_enter;
    vec3 p_exit = ro + rd * t_exit;
    
    // 对每个轴，找到射线穿过的第一个和最后一个整数平面
    // 然后检查这些平面交点处是否命中网格线
    for (int axis = 0; axis < 3; axis++) {
        if (abs(rd[axis]) > DEBUG_EPSILON) {
            float coord_first = (rd[axis] > 0.0) ? ceil(p_enter[axis]) : floor(p_enter[axis]);
            float coord_last = (rd[axis] > 0.0) ? floor(p_exit[axis]) : ceil(p_exit[axis]);
            
            // 检查首尾平面
            if (_check_plane_intersection(ro, rd, inv_rd, axis, coord_first, t_enter, t_exit, grid_size, local_thickness)) return 1.0;
            if (coord_last != coord_first && _check_plane_intersection(ro, rd, inv_rd, axis, coord_last, t_enter, t_exit, grid_size, local_thickness)) return 1.0;
            
            // 检查中间平面(可以去除以加速，但可能增加噪点)
            float coord_mid = floor((coord_first + coord_last) * 0.5);
            if (coord_mid != coord_first && coord_mid != coord_last) {
                if (_check_plane_intersection(ro, rd, inv_rd, axis, coord_mid, t_enter, t_exit, grid_size, local_thickness)) return 1.0;
            }
        }
    }
    
    return 0.0;
}

// 带颜色的 page_table 网格渲染
vec4 debug_page_table_grid_transformed_colored(vec3 ray_origin, vec3 ray_dir, float thickness, vec3 color) {
    float hit = debug_page_table_grid_transformed(ray_origin, ray_dir, thickness);
    return vec4(color, hit);
}
