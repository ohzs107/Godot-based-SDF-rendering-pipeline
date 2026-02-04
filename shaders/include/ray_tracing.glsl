// ==================== 光线追踪函数库 ====================
// 虚拟纹理 SDF 渲染 - 非迭代解析求交
// 参考论文: https://jcgt.org/published/0011/03/06/paper-lowres.pdf
//
// 依赖:
//   - dda.glsl (提供 DDA 遍历函数和辅助函数，已包含 aabb.glsl)
//   - texture_sampling.glsl (提供 VoxelData 结构体和纹理采样函数)
//   - bbox.glsl (提供包围盒访问函数)
//
// 注意: Godot 不支持嵌套 #include，必须在主 shader 文件中按正确顺序包含:
//   uniforms.glsl → bbox.glsl → aabb.glsl → dda.glsl → texture_sampling.glsl → ray_tracing.glsl

// ==================== 常量 ====================
const float EPSILON = 1e-6;

// 是否使用平滑法线（Dual-Voxel 连续法线）
// true: 使用 compute_continuous_normal_from_block 计算平滑法线（高质量，较慢）
// false: 使用三线性插值梯度计算法线（快速，可能有体素边界不连续）
const bool USE_SMOOTH_NORMAL = false;

// ==================== 结构体 ====================
struct RayHitResult {
    bool hit;
    vec3 world_pos;
    vec3 tex_coord;
    float sdf;
    vec3 normal;
    vec3 tangent;
};

// VoxelData 结构体定义在 texture_sampling.glsl 中
// DDA 辅助函数定义在 dda.glsl 中

// ==================== 三线性插值函数库 ====================
// 统一的 k 系数计算和三线性插值相关函数
// k 系数定义（论文公式 3）:
//   f(p) = k0 + k1*x + k2*y + k3*xy + k4*z + k5*xz + k6*yz + k7*xyz

// 计算 k 系数（所有三线性相关计算的基础）
void compute_k_coefficients(float s[8], out float k[8]) {
    k[0] = s[0];
    k[1] = s[1] - s[0];
    k[2] = s[2] - s[0];
    k[3] = s[3] - s[2] - s[1] + s[0];
    k[4] = s[4] - s[0];
    k[5] = s[5] - s[4] - s[1] + s[0];
    k[6] = s[6] - s[4] - s[2] + s[0];
    k[7] = s[7] - s[6] - s[5] + s[4] - s[3] + s[2] + s[1] - s[0];
}

// 使用 k 系数计算三线性插值值
// f(p) = k0 + k1*x + k2*y + k3*xy + k4*z + k5*xz + k6*yz + k7*xyz
float trilinear_from_k(vec3 p, float k[8]) {
    return k[0] + k[1] * p.x + k[2] * p.y + k[3] * p.x * p.y
         + k[4] * p.z + k[5] * p.x * p.z + k[6] * p.y * p.z
         + k[7] * p.x * p.y * p.z;
}

// 使用 k 系数计算三线性插值的解析梯度
// ∂f/∂x = k1 + k3*y + k5*z + k7*yz
// ∂f/∂y = k2 + k3*x + k6*z + k7*xz  
// ∂f/∂z = k4 + k5*x + k6*y + k7*xy
vec3 trilinear_gradient_from_k(vec3 p, float k[8]) {
    float xy = p.x * p.y;
    float xz = p.x * p.z;
    float yz = p.y * p.z;
    return vec3(
        k[1] + k[3] * p.y + k[5] * p.z + k[7] * yz,
        k[2] + k[3] * p.x + k[6] * p.z + k[7] * xz,
        k[4] + k[5] * p.x + k[6] * p.y + k[7] * xy
    );
}

// 三线性插值（直接从角点值计算，用于简单场景）
float trilinear_interpolate(vec3 p, float s[8]) {
    float s00 = mix(s[0], s[1], p.x);
    float s01 = mix(s[2], s[3], p.x);
    float s10 = mix(s[4], s[5], p.x);
    float s11 = mix(s[6], s[7], p.x);
    return mix(mix(s00, s01, p.y), mix(s10, s11, p.y), p.z);
}

// 三线性插值梯度（直接从角点值计算，用于简单场景）
vec3 trilinear_gradient(vec3 p, float s[8]) {
    float k[8];
    compute_k_coefficients(s, k);
    return trilinear_gradient_from_k(p, k);
}

// ==================== 辅助函数 ====================

// 构建三次多项式系数（模块化计算）
void compute_cubic_coefficients(vec3 o, vec3 d, float k[8], out float c[4]) {
    // 预计算常用项
    float ox_dy = o.x * d.y;
    float oy_dx = o.y * d.x;
    float ox_dz = o.x * d.z;
    float oz_dx = o.z * d.x;
    float oy_dz = o.y * d.z;
    float oz_dy = o.z * d.y;
    
    float dx_dy = d.x * d.y;
    float dx_dz = d.x * d.z;
    float dy_dz = d.y * d.z;
    
    float ox_oy = o.x * o.y;
    float ox_oz = o.x * o.z;
    float oy_oz = o.y * o.z;
    
    // 三次多项式系数：c3*t^3 + c2*t^2 + c1*t + c0 = 0
    c[3] = k[7] * d.x * d.y * d.z;
    c[2] = k[3] * dx_dy + k[5] * dx_dz + k[6] * dy_dz +
           k[7] * (ox_dy * d.z + oy_dx * d.z + oz_dx * d.y);
    c[1] = k[1] * d.x + k[2] * d.y + k[4] * d.z +
           k[3] * (ox_dy + oy_dx) + k[5] * (ox_dz + oz_dx) + k[6] * (oy_dz + oz_dy) +
           k[7] * (ox_oy * d.z + ox_oz * d.y + oy_oz * d.x);
    c[0] = k[0] + k[1] * o.x + k[2] * o.y + k[4] * o.z +
           k[3] * ox_oy + k[5] * ox_oz + k[6] * oy_oz +
           k[7] * ox_oy * o.z;
}

// 验证根的有效性（边界检查 + SDF 验证）
bool validate_root(float t, vec3 o, vec3 d, float sdf[8], float boundary_eps, float sdf_tolerance) {
    if (t < -boundary_eps) return false;
    
    vec3 hit_local = o + t * d;
    if (!all(greaterThanEqual(hit_local, vec3(-boundary_eps))) ||
        !all(lessThanEqual(hit_local, vec3(1.0 + boundary_eps)))) {
        return false;
    }
    
    // SDF 验证
    vec3 clamped_hit = clamp(hit_local, vec3(0.0), vec3(1.0));
    float hit_sdf = trilinear_interpolate(clamped_hit, sdf);
    return abs(hit_sdf) < sdf_tolerance;
}

// Newton法查找交点（优化版：解析梯度 + 减少迭代次数）
// 三线性SDF + bracket情况下，Newton是二阶收敛，3-4次迭代足够
bool newton_search_intersection(vec3 o, vec3 d, float sdf[8], out float out_t) {
    // 计算射线在 voxel 内的 t 范围
    vec3 t_min_vec = (vec3(0.0) - o) / d;
    vec3 t_max_vec = (vec3(1.0) - o) / d;
    vec3 t_enter = min(t_min_vec, t_max_vec);
    vec3 t_exit = max(t_min_vec, t_max_vec);

    float t_start = max(max(t_enter.x, t_enter.y), max(t_enter.z, 0.0));
    float t_end = min(min(t_exit.x, t_exit.y), t_exit.z);

    if (t_end <= t_start) return false;

    // 检查端点 SDF 符号
    vec3 p_start = clamp(o + t_start * d, vec3(0.0), vec3(1.0));
    vec3 p_end = clamp(o + t_end * d, vec3(0.0), vec3(1.0));
    float sdf_start = trilinear_interpolate(p_start, sdf);
    float sdf_end = trilinear_interpolate(p_end, sdf);

    if (sdf_start * sdf_end >= 0.0) return false; // 同号，无交点

    // Newton法参数（优化：减少迭代次数）
    const int NEWTON_STEPS = 4;  // 二阶收敛，4次足够
    const float MIN_DERIVATIVE = 1e-6;
    const float CONVERGENCE_TOL = 1e-5;

    // 选择初始猜测：更接近零点的端点
    float t = (abs(sdf_start) < abs(sdf_end)) ? t_start : t_end;

    // Newton迭代: t_new = t - f(t) / f'(t)
    for (int iter = 0; iter < NEWTON_STEPS; iter++) {
        vec3 p = clamp(o + t * d, vec3(0.0), vec3(1.0));
        float f = trilinear_interpolate(p, sdf);

        // 使用解析梯度（比数值微分快4倍）
        vec3 grad = trilinear_gradient(p, sdf);

        // f'(t) = gradient · ray_direction (链式法则)
        float df_dt = dot(grad, d);

        // 防止除零：退化为二分法的一步
        if (abs(df_dt) < MIN_DERIVATIVE) {
            float t_mid = (t_start + t_end) * 0.5;
            vec3 p_mid = clamp(o + t_mid * d, vec3(0.0), vec3(1.0));
            float sdf_mid = trilinear_interpolate(p_mid, sdf);

            if (sdf_start * sdf_mid < 0.0) {
                t_end = t_mid;
                sdf_end = sdf_mid;
            } else {
                t_start = t_mid;
                sdf_start = sdf_mid;
            }
            t = (t_start + t_end) * 0.5;
            continue;
        }

        // Newton步骤
        float t_new = t - f / df_dt;

        // 确保新的t在有效范围内
        t_new = clamp(t_new, t_start, t_end);

        // 检查收敛
        if (abs(t_new - t) < CONVERGENCE_TOL || abs(f) < CONVERGENCE_TOL) {
            out_t = t_new;
            return true;
        }

        // 更新搜索范围（保持根在区间内）
        vec3 p_new = clamp(o + t_new * d, vec3(0.0), vec3(1.0));
        float sdf_new = trilinear_interpolate(p_new, sdf);

        if (sdf_start * sdf_new < 0.0) {
            t_end = t_new;
            sdf_end = sdf_new;
        } else {
            t_start = t_new;
            sdf_start = sdf_new;
        }

        t = t_new;
    }

    out_t = t;
    return true;
}

// sample_and_compute_gradient 和 compute_continuous_normal_from_block 定义在 texture_sampling.glsl 中

// 解析求解三次方程
int solve_cubic(float c3, float c2, float c1, float c0, out float roots[3]) {
    // 退化情况处理阈值（增大以提高数值稳定性）
    const float CUBIC_EPS = 1e-4;
    
    if (abs(c3) < CUBIC_EPS) {
        // 退化为二次方程
        if (abs(c2) < CUBIC_EPS) {
            // 退化为一次方程
            if (abs(c1) < CUBIC_EPS) return 0;
            roots[0] = -c0 / c1;
            return 1;
        }
        float disc = c1 * c1 - 4.0 * c2 * c0;
        if (disc < 0.0) return 0;
        disc = sqrt(disc);
        roots[0] = (-c1 - disc) / (2.0 * c2);
        roots[1] = (-c1 + disc) / (2.0 * c2);
        return 2;
    }

    float a = c2 / c3;
    float b = c1 / c3;
    float c = c0 / c3;

    float p = b - a * a / 3.0;
    float q = 2.0 * a * a * a / 27.0 - a * b / 3.0 + c;

    float disc = q * q / 4.0 + p * p * p / 27.0;
    float offset = -a / 3.0;

    // 判别式阈值（增大以减少数值误差导致的错误分支）
    const float DISC_EPS = 1e-6;
    
    if (disc > DISC_EPS) {
        // 一个实根
        float sqrtDisc = sqrt(disc);
        float u = -q / 2.0 + sqrtDisc;
        float v = -q / 2.0 - sqrtDisc;
        u = sign(u) * pow(abs(u), 1.0 / 3.0);
        v = sign(v) * pow(abs(v), 1.0 / 3.0);
        roots[0] = u + v + offset;
        return 1;
    } else if (disc < -DISC_EPS) {
        // 三个实根
        float r = sqrt(-p * p * p / 27.0);
        if (r < CUBIC_EPS) {
            // 特殊情况：三个相等的根
            roots[0] = offset;
            return 1;
        }
        float phi = acos(clamp(-q / (2.0 * r), -1.0, 1.0));
        float cube_root_r = pow(r, 1.0 / 3.0);
        roots[0] = 2.0 * cube_root_r * cos(phi / 3.0) + offset;
        roots[1] = 2.0 * cube_root_r * cos((phi + 2.0 * 3.14159265) / 3.0) + offset;
        roots[2] = 2.0 * cube_root_r * cos((phi + 4.0 * 3.14159265) / 3.0) + offset;
        return 3;
    } else {
        // 判别式接近零：有重根
        // 返回所有三个根（即使有些是重复的），让调用者处理
        float u = sign(-q / 2.0) * pow(abs(q / 2.0) + CUBIC_EPS, 1.0 / 3.0);
        roots[0] = 2.0 * u + offset;
        roots[1] = -u + offset;
        roots[2] = -u + offset;  // 第三个根等于第二个
        return 3;  // 返回 3 以便调用者检查所有可能的根
    }
}

// 检查 voxel 是否包含等值面（基于 min/max 角点值）
// 论文 Section 3.1: 如果 min <= iso <= max，则表面可能穿过该 voxel
bool voxel_contains_surface(float sdf[8]) {
    float min_val = sdf[0];
    float max_val = sdf[0];
    for (int i = 1; i < 8; i++) {
        min_val = min(min_val, sdf[i]);
        max_val = max(max_val, sdf[i]);
    }
    return min_val <= 0.0 && max_val >= 0.0;
}

// 求解射线与 voxel 内 SDF 等值面的交点
// 基于论文 Section 3.1: Analytic Intersection
// 
// 论文 p.103 关于边界问题的解决方案：
// "We use a small epsilon to relax the boundary check, allowing hits slightly 
//  outside the voxel. This ensures that intersections exactly on voxel boundaries 
//  are not missed by both neighboring voxels."
// 
// 关键点：
// 1. 放松边界检查到 [-ε, 1+ε]，让相邻 voxel 都能检测边界交点
// 2. 不要对边界附近的 SDF 值验证过于严格
// 3. 优先选择最早的有效交点（smallest positive t）
bool intersect_voxel_sdf(VoxelData data, out float out_t, out vec3 out_normal) {
    vec3 o = data.hit_pos - data.box_min;
    o = clamp(o, vec3(0.0), vec3(1.0));
    vec3 d = data.ray_dir;

    // 首先检查当前 voxel 是否包含表面（快速剔除）
    if (!voxel_contains_surface(data.sdf)) {
        return false;
    }

    float k[8];
    compute_k_coefficients(data.sdf, k);

    // 构建三次多项式系数
    float coeffs[4];
    compute_cubic_coefficients(o, d, k, coeffs);

    float roots[3];
    int num_roots = solve_cubic(coeffs[3], coeffs[2], coeffs[1], coeffs[0], roots);

    float best_t = 1e10;
    bool found = false;
    
    // 常数定义
    const float BOUNDARY_EPS = 0.05;
    const float SDF_TOLERANCE = 0.05;
    
    // 检查所有解析根
    for (int i = 0; i < num_roots; i++) {
        if (validate_root(roots[i], o, d, data.sdf, BOUNDARY_EPS, SDF_TOLERANCE)) {
            if (roots[i] < best_t) {
                best_t = max(roots[i], 0.0);
                found = true;
            }
        }
    }

    // 入口点检查
    if (!found) {
        float entry_sdf = trilinear_interpolate(o, data.sdf);
        if (abs(entry_sdf) < SDF_TOLERANCE) {
            best_t = 0.0;
            found = true;
        }
    }

    // Newton法后备方案
    if (!found) {
        found = newton_search_intersection(o, d, data.sdf, best_t);
    }

    if (!found) return false;

    // 计算体素内归一化击中位置 [0,1]
    vec3 voxel_hit_pos = clamp(o + best_t * d, vec3(0.0), vec3(1.0));
    
    // 计算 page_table 空间击中位置（用于平滑法线）
    vec3 local_hit_pos = data.box_min + voxel_hit_pos;
    
    // 计算局部空间法线
    vec3 local_normal;
    if (USE_SMOOTH_NORMAL) {
        // Dual-Voxel 方法：使用 4×4×4 邻域计算连续法线（高质量）
        local_normal = compute_continuous_normal_from_block(data.block_origin, local_hit_pos, data.voxel_coord);
    } else {
        // 简单梯度法：使用体素内归一化坐标计算梯度（快速）
        local_normal = normalize(trilinear_gradient(voxel_hit_pos, data.sdf));
    }
    
    out_normal = local_normal;
    out_t = best_t;

    return true;
}

// ==================== 细粒度 Page Table DDA ====================

// 在 sparse block 对应的 4×4×4 区域内进行细粒度 DDA
// sparse_voxel: sparse_index 中的体素坐标
// 返回: 是否命中表面，如果命中则填充 result
bool trace_sparse_block(
    ivec3 sparse_voxel, 
    vec3 local_ray_origin, 
    vec3 local_ray_dir,
    float total_t_offset,
    inout RayHitResult result
) {
    // 使用 FineDDAState 进行细粒度遍历
    FineDDAState fine_dda;
    if (!init_fine_dda(sparse_voxel, local_ray_origin, local_ray_dir, fine_dda)) {
        return false;
    }
    
    // 细粒度 DDA 遍历
    for (int i = 0; i < MAX_FINE_STEPS; i++) {
        // 边界检查：是否还在当前 sparse block 范围内
        if (!fine_dda_in_block(fine_dda)) {
            break; // 离开当前 sparse block，返回上层继续
        }
        
        // 检查 page_table 是否有数据
        uint page_value = texelFetch(page_table, fine_dda.voxel, 0).r;
        if (page_value != 0u) {
            vec3 voxel_min = vec3(fine_dda.voxel);
            vec3 voxel_max = voxel_min + vec3(1.0);
            float t_enter, t_exit;
            
            if (ray_aabb_intersection(fine_dda.block_origin, fine_dda.dir, voxel_min, voxel_max, t_enter, t_exit)) {
                float t_start = max(t_enter, 0.0);
                vec3 hit_pos = fine_dda.block_origin + fine_dda.dir * t_start;
                VoxelData voxel_data = sample_voxel_data(fine_dda.voxel, hit_pos, fine_dda.dir);
                
                float sdf_t;
                vec3 local_normal;
                if (intersect_voxel_sdf(voxel_data, sdf_t, local_normal)) {
                    float final_t = fine_dda.block_t_offset + t_start + sdf_t;
                    result.hit = true;
                    
                    // 使用原始射线起点计算世界坐标，避免精度损失
                    vec3 local_hit_pos = local_ray_origin + local_ray_dir * (total_t_offset + final_t);
                    result.world_pos = transform_position_to_world(local_hit_pos);
                    
                    // 纹理坐标
                    vec3 normalized_coord = local_hit_pos / vec3(u_page_table_size);
                    result.tex_coord = normalized_coord * 2.0 - 1.0;
                    
                    // SDF 值
                    vec3 voxel_local_hit = local_hit_pos - vec3(fine_dda.voxel);
                    voxel_local_hit = clamp(voxel_local_hit, vec3(0.0), vec3(1.0));
                    result.sdf = trilinear_interpolate(voxel_local_hit, voxel_data.sdf);
                    
                    // 法向量变换
                    result.normal = transform_normal_to_world(local_normal);
                    
                    // 切向量
                    vec3 abs_normal = abs(result.normal);
                    vec3 up_vec = (abs_normal.x < abs_normal.y)
                        ? ((abs_normal.x < abs_normal.z) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0))
                        : ((abs_normal.y < abs_normal.z) ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
                    result.tangent = normalize(cross(result.normal, up_vec));
                    
                    return true;
                }
            }
        }
        
        // DDA 步进
        fine_dda_step(fine_dda);
    }
    
    return false;
}

// 带边界限制的细粒度 DDA
// 限制追踪范围在指定的包围盒边界内
bool trace_sparse_block_bounded(
    ivec3 sparse_voxel, 
    vec3 local_ray_origin, 
    vec3 local_ray_dir,
    float total_t_offset,
    vec3 bbox_min,
    vec3 bbox_max,
    inout RayHitResult result
) {
    // 使用 FineDDAState 进行细粒度遍历
    FineDDAState fine_dda;
    if (!init_fine_dda(sparse_voxel, local_ray_origin, local_ray_dir, fine_dda)) {
        return false;
    }
    
    // 计算有效的体素范围（限制在包围盒内）
    ivec3 voxel_min_bound = max(ivec3(floor(bbox_min)), fine_dda.block_min);
    ivec3 voxel_max_bound = min(ivec3(ceil(bbox_max)), fine_dda.block_max);
    
    // 细粒度 DDA 遍历
    for (int i = 0; i < MAX_FINE_STEPS; i++) {
        // 边界检查：超出包围盒范围则停止
        if (any(lessThan(fine_dda.voxel, voxel_min_bound)) || 
            any(greaterThanEqual(fine_dda.voxel, voxel_max_bound))) {
            break;
        }
        
        // 检查 page_table 是否有数据
        uint page_value = texelFetch(page_table, fine_dda.voxel, 0).r;
        if (page_value != 0u) {
            vec3 voxel_min = vec3(fine_dda.voxel);
            vec3 voxel_max = voxel_min + vec3(1.0);
            float t_enter, t_exit;
            
            if (ray_aabb_intersection(fine_dda.block_origin, fine_dda.dir, voxel_min, voxel_max, t_enter, t_exit)) {
                float t_start = max(t_enter, 0.0);
                vec3 hit_pos = fine_dda.block_origin + fine_dda.dir * t_start;
                VoxelData voxel_data = sample_voxel_data(fine_dda.voxel, hit_pos, fine_dda.dir);
                
                float sdf_t;
                vec3 local_normal;
                if (intersect_voxel_sdf(voxel_data, sdf_t, local_normal)) {
                    float final_t = fine_dda.block_t_offset + t_start + sdf_t;
                    
                    // 计算局部击中位置
                    vec3 local_hit_pos = local_ray_origin + local_ray_dir * (total_t_offset + final_t);
                    
                    // 验证击中点是否在包围盒内（添加小margin）
                    if (any(lessThan(local_hit_pos, bbox_min - vec3(0.5))) ||
                        any(greaterThan(local_hit_pos, bbox_max + vec3(0.5)))) {
                        // 击中点超出包围盒，继续搜索
                        fine_dda_step(fine_dda);
                        continue;
                    }
                    
                    result.hit = true;
                    result.world_pos = transform_position_to_world(local_hit_pos);
                    
                    // 纹理坐标
                    vec3 normalized_coord = local_hit_pos / vec3(u_page_table_size);
                    result.tex_coord = normalized_coord * 2.0 - 1.0;
                    
                    // SDF 值
                    vec3 voxel_local_hit = local_hit_pos - vec3(fine_dda.voxel);
                    voxel_local_hit = clamp(voxel_local_hit, vec3(0.0), vec3(1.0));
                    result.sdf = trilinear_interpolate(voxel_local_hit, voxel_data.sdf);
                    
                    // 法向量变换
                    result.normal = transform_normal_to_world(local_normal);
                    
                    // 切向量
                    vec3 abs_normal = abs(result.normal);
                    vec3 up_vec = (abs_normal.x < abs_normal.y)
                        ? ((abs_normal.x < abs_normal.z) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0))
                        : ((abs_normal.y < abs_normal.z) ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
                    result.tangent = normalize(cross(result.normal, up_vec));
                    
                    return true;
                }
            }
        }
        
        // DDA 步进
        fine_dda_step(fine_dda);
    }
    
    return false;
}


// ==================== 包围盒加速结构 ====================
// 使用 bounding_box_array 快速跳过 page_table 中的大片空白区域
//
// bounding_box_array 结构:
//   - bbox_count: 包围盒数量
//   - bbox_data[]: 每个包围盒占用 2 个 ivec4 [bb_min, bb_max]
//                  坐标为 page_table 局部空间坐标

// 射线与包围盒数组求交，返回最近的交点信息
// local_ray_origin: 局部空间射线原点
// local_ray_dir: 局部空间射线方向
// out_t_min: 最近包围盒的进入 t 值
// out_t_max: 最近包围盒的离开 t 值
// 返回: 是否命中任何包围盒
bool ray_bounding_box_array_intersection(
    vec3 local_ray_origin, 
    vec3 local_ray_dir, 
    out float out_t_min, 
    out float out_t_max
) {
    uint bbox_count = bbox_get_count();
    
    // 无包围盒时返回 false，让调用者使用整个 page_table 范围
    if (bbox_count == 0u) {
        return false;
    }
    
    float closest_t_min = 1e30;
    float closest_t_max = -1e30;
    bool any_hit = false;
    
    // 遍历所有包围盒，找到所有相交包围盒的并集
    // 限制最大检查数量以避免性能问题
    uint max_bbox = bbox_get_valid_count();
    
    for (uint i = 0u; i < max_bbox; i++) {
        // 使用 bbox 库函数获取包围盒数据
        vec3 bb_min = bbox_get_min(i);
        vec3 bb_max = bbox_get_max(i);
        // transform 数据可通过 bbox_get_offset(i) 和 bbox_get_scale(i) 获取
        
        // 验证包围盒有效性（min < max）
        if (any(greaterThanEqual(bb_min, bb_max))) {
            continue;
        }
        
        float t_min, t_max;
        if (ray_aabb_intersection(local_ray_origin, local_ray_dir, bb_min, bb_max, t_min, t_max)) {
            any_hit = true;
            // 记录最近的进入点和最远的离开点（包围盒并集）
            closest_t_min = min(closest_t_min, t_min);
            closest_t_max = max(closest_t_max, t_max);
        }
    }
    
    if (any_hit) {
        out_t_min = closest_t_min;
        out_t_max = closest_t_max;
    }
    
    return any_hit;
}

// 将点投影到最近的体素边界
// 用于在跳过空白区域后，精确定位到体素网格上
vec3 snap_to_voxel_boundary(vec3 pos, vec3 ray_dir, ivec3 grid_size) {
    // 计算当前位置所在的体素
    ivec3 voxel = ivec3(floor(pos));
    voxel = clamp(voxel, ivec3(0), grid_size - 1);
    
    // 根据射线方向，计算到下一个体素边界的距离
    vec3 voxel_min = vec3(voxel);
    vec3 voxel_max = vec3(voxel + 1);
    
    // 如果已经在体素内部，直接返回
    if (all(greaterThanEqual(pos, voxel_min)) && all(lessThan(pos, voxel_max))) {
        return pos;
    }
    
    // 否则调整到体素边界
    return clamp(pos, vec3(0.0), vec3(grid_size));
}

// ==================== 主要求交函数 ====================
// 两级 DDA 射线求交函数（带世界变换支持）
//
// 加速结构：
//   - 首先使用 bounding_box_array 快速跳过大片空白区域
//   - 将射线投影到最近包围盒的表面
//
// 两级遍历架构:
// 第一级: Sparse Index DDA
//   - 遍历 sparse_index 纹理（大小为 page_table_size / 4）
//   - 每个 sparse 体素对应 page_table 的 4×4×4 区域
//   - sparse_index 值 > 0 表示该区域内有活跃数据
//   - 快速跳过完全空白的大区域
//
// 第二级: Page Table DDA
//   - 当 sparse_index 显示某区域有内容时
//   - 对该 4×4×4 区域内的 page_table 进行细粒度 DDA
//   - 找到具体的 voxel 并执行解析求交
//
// 坐标系转换说明：
// 1. 世界空间 (World Space): 场景中的绝对坐标系
// 2. Page Table 局部空间: [0, u_page_table_size] 范围的整数网格坐标
// 3. Sparse Index 空间: [0, u_sparse_index_size] = [0, u_page_table_size/4]
RayHitResult trace_ray(vec3 ray_origin, vec3 ray_dir) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);

    // 将射线从世界空间变换到 page_table 局部空间
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);

    // 使用最长边作为立方体映射基准
    float max_dim = float(u_page_table_max_dim);
    vec3 local_min = vec3(0.0);
    vec3 local_max = vec3(max_dim);  // 立方体边界

    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, local_min, local_max, tMin, tMax)) {
        return result;
    }

    // ==================== 包围盒加速结构 ====================
    // 使用 bounding_box_array 快速跳过大片空白区域
    // 将射线投影到最近包围盒的表面，跳过空白区域
    float bbox_t_min, bbox_t_max;
    bool has_bbox_hit = ray_bounding_box_array_intersection(
        local_ray_origin, local_ray_dir, 
        bbox_t_min, bbox_t_max
    );
    
    // 如果射线原点在包围盒外部，将其投影到包围盒表面
    vec3 traversal_origin = local_ray_origin;
    float total_t_offset = 0.0;
    
    if (has_bbox_hit) {
        // 使用包围盒加速：但添加安全margin避免跳过边界体素
        // 包围盒向外扩展1个体素的距离作为安全边界
        float voxel_margin = 1.5;  // 稍大于1个体素的margin
        float effective_t_min = max(bbox_t_min - voxel_margin, tMin);
        float effective_t_max = min(bbox_t_max + voxel_margin, tMax);
        
        if (effective_t_min > effective_t_max) {
            // 包围盒与整体边界不相交，无法命中
            return result;
        }
        
        if (effective_t_min > 0.0) {
            // 减小epsilon避免精度问题
            total_t_offset = effective_t_min + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
            // 直接clamp到有效范围，不使用snap_to_voxel_boundary避免位置偏移
            traversal_origin = clamp(traversal_origin, vec3(0.0), vec3(max_dim));
        }
    } else {
        // 无包围盒数据，使用整体边界
        if (tMin > 0.0) {
            total_t_offset = tMin + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
        }
    }
    
    float remaining_dist = tMax - total_t_offset;
    
    // ==================== 第一级: Sparse Index DDA ====================
    // 使用 SparseDDAState 进行稀疏遍历
    ivec3 sparse_size = ivec3(u_sparse_index_size);
    SparseDDAState sparse_dda = init_sparse_dda(traversal_origin, local_ray_dir, sparse_size);

    // Sparse DDA 主循环
    for (int sparse_i = 0; sparse_i < MAX_SPARSE_STEPS; sparse_i++) {
        // 边界检查
        if (!sparse_dda_in_bounds(sparse_dda)) {
            return result;
        }
        
        // 检查 sparse_index 是否有数据
        uint sparse_value = texelFetch(sparse_index, sparse_dda.voxel, 0).r;
        
        if (sparse_value != 0u) {
            // ==================== 第二级: Page Table DDA ====================
            // 该 sparse block 内有数据，进入细粒度遍历
            if (trace_sparse_block(sparse_dda.voxel, local_ray_origin, local_ray_dir, total_t_offset, result)) {
                return result; // 命中表面
            }
        }
        
        // 获取当前 t 值用于距离检查
        float sparse_min_t = sparse_dda_get_min_t(sparse_dda);
        
        // 距离检查
        if (sparse_min_t > remaining_dist || sparse_min_t > MAX_DIST) {
            return result;
        }
        
        // Sparse DDA 步进
        sparse_dda_step(sparse_dda);
    }

    return result;
}

// ==================== 直接 Page Table 遍历（不使用 sparse_index）====================
// 用于 LOD 系统的后备方案，避免 sparse_index 依赖
// 直接在 page_table 级别进行 DDA 遍历
//
// 注意：此函数比 trace_ray 慢，但不依赖 sparse_index
// 仅在 LOD 层级需要退回到主 page_table 时使用
RayHitResult trace_ray_direct(vec3 ray_origin, vec3 ray_dir) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);

    // 将射线从世界空间变换到 page_table 局部空间
    vec3 local_ray_origin = ray_origin;
    vec3 local_ray_dir = ray_dir;
    transform_ray_to_local(local_ray_origin, local_ray_dir);

    // 使用 page_table 尺寸作为边界
    vec3 local_min = vec3(0.0);
    vec3 local_max = vec3(u_page_table_size);

    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, local_min, local_max, tMin, tMax)) {
        return result;
    }

    // 使用包围盒加速（可选，仍然有用）
    float bbox_t_min, bbox_t_max;
    bool has_bbox_hit = ray_bounding_box_array_intersection(
        local_ray_origin, local_ray_dir, 
        bbox_t_min, bbox_t_max
    );
    
    vec3 traversal_origin = local_ray_origin;
    float total_t_offset = 0.0;
    
    if (has_bbox_hit) {
        // 添加安全margin避免遗漏边界体素
        float voxel_margin = 1.5;
        float effective_t_min = max(bbox_t_min - voxel_margin, tMin);
        float effective_t_max = min(bbox_t_max + voxel_margin, tMax);
        
        if (effective_t_min > effective_t_max) {
            return result;
        }
        
        if (effective_t_min > 0.0) {
            total_t_offset = effective_t_min + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
            traversal_origin = clamp(traversal_origin, vec3(0.0), vec3(u_page_table_size));
        }
    } else {
        if (tMin > 0.0) {
            total_t_offset = tMin + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
        }
    }

    // 直接使用 page_table 级别的 DDA（体素大小 = 1）
    ivec3 grid_size = ivec3(u_page_table_size);
    DDAState dda = init_dda(traversal_origin, local_ray_dir, int(u_page_table_max_dim));
    
    // 限制最大步数
    const int MAX_DIRECT_STEPS = 256;
    
    for (int i = 0; i < MAX_DIRECT_STEPS; i++) {
        // 边界检查
        if (any(lessThan(dda.voxel, ivec3(0))) || any(greaterThanEqual(dda.voxel, grid_size))) {
            break;
        }
        
        // 检查 page_table 是否有数据
        uint page_value = texelFetch(page_table, dda.voxel, 0).r;
        
        if (page_value != 0u) {
            // 找到有数据的体素，进行 SDF 求交
            vec3 voxel_min = vec3(dda.voxel);
            vec3 voxel_max = voxel_min + vec3(1.0);
            float t_enter, t_exit;
            
            if (ray_aabb_intersection(local_ray_origin, local_ray_dir, voxel_min, voxel_max, t_enter, t_exit)) {
                float t_start = max(t_enter, 0.0);
                vec3 hit_pos = local_ray_origin + local_ray_dir * t_start;
                VoxelData voxel_data = sample_voxel_data(dda.voxel, hit_pos, local_ray_dir);
                
                float sdf_t;
                vec3 local_normal;
                if (intersect_voxel_sdf(voxel_data, sdf_t, local_normal)) {
                    result.hit = true;
                    
                    vec3 local_hit_pos = local_ray_origin + local_ray_dir * (t_start + sdf_t);
                    result.world_pos = transform_position_to_world(local_hit_pos);
                    
                    vec3 normalized_coord = local_hit_pos / vec3(u_page_table_size);
                    result.tex_coord = normalized_coord * 2.0 - 1.0;
                    
                    vec3 voxel_local_hit = local_hit_pos - vec3(dda.voxel);
                    voxel_local_hit = clamp(voxel_local_hit, vec3(0.0), vec3(1.0));
                    result.sdf = trilinear_interpolate(voxel_local_hit, voxel_data.sdf);
                    
                    result.normal = transform_normal_to_world(local_normal);
                    
                    vec3 abs_normal = abs(result.normal);
                    vec3 up_vec = (abs_normal.x < abs_normal.y)
                        ? ((abs_normal.x < abs_normal.z) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0))
                        : ((abs_normal.y < abs_normal.z) ? vec3(0.0, 1.0, 0.0) : vec3(0.0, 0.0, 1.0));
                    result.tangent = normalize(cross(result.normal, up_vec));
                    
                    return result;
                }
            }
        }
        
        // 距离检查
        float current_t = dda_get_min_t(dda);
        if (current_t > MAX_DIST) {
            break;
        }
        
        // DDA 步进
        dda_step(dda);
    }

    return result;
}

// ==================== 带边界限制的光线追踪 ====================
// 限制追踪范围在指定的包围盒边界内
// 超出边界则判定为未击中
//
// 参数:
//   world_ray_origin: 世界空间射线原点
//   world_ray_dir: 世界空间射线方向
//   local_ray_origin: 已变换到局部空间的射线原点
//   local_ray_dir: 已变换到局部空间的射线方向
//   bbox_min/bbox_max: page_table 空间中的包围盒边界
// 返回: RayHitResult 包含击中信息
RayHitResult trace_ray_bounded(
    vec3 world_ray_origin, 
    vec3 world_ray_dir,
    vec3 local_ray_origin, 
    vec3 local_ray_dir,
    vec3 bbox_min,
    vec3 bbox_max
) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);

    // 计算射线与包围盒边界的交点
    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, bbox_min, bbox_max, tMin, tMax)) {
        return result;
    }

    // 计算遍历起点
    vec3 traversal_origin = local_ray_origin;
    float total_t_offset = 0.0;
    
    if (tMin > 0.0) {
        total_t_offset = tMin + DDA_EPSILON * 0.1;
        traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
        traversal_origin = clamp(traversal_origin, bbox_min, bbox_max);
    }
    
    float remaining_dist = tMax - total_t_offset;
    
    // 计算 sparse_index 空间中的有效范围
    ivec3 sparse_min = ivec3(floor(bbox_min / 4.0));
    ivec3 sparse_max = ivec3(ceil(bbox_max / 4.0));
    ivec3 sparse_size = ivec3(u_sparse_index_size);
    sparse_min = max(sparse_min, ivec3(0));
    sparse_max = min(sparse_max, sparse_size);
    
    // ==================== 第一级: Sparse Index DDA ====================
    SparseDDAState sparse_dda = init_sparse_dda(traversal_origin, local_ray_dir, sparse_size);

    // Sparse DDA 主循环
    for (int sparse_i = 0; sparse_i < MAX_SPARSE_STEPS; sparse_i++) {
        // 边界检查：超出包围盒对应的 sparse 范围则停止
        if (any(lessThan(sparse_dda.voxel, sparse_min)) || 
            any(greaterThanEqual(sparse_dda.voxel, sparse_max))) {
            return result;
        }
        
        // 检查 sparse_index 是否有数据
        uint sparse_value = texelFetch(sparse_index, sparse_dda.voxel, 0).r;
        
        if (sparse_value != 0u) {
            // ==================== 第二级: Page Table DDA ====================
            if (trace_sparse_block_bounded(sparse_dda.voxel, local_ray_origin, local_ray_dir, 
                                           total_t_offset, bbox_min, bbox_max, result)) {
                return result; // 命中表面
            }
        }
        
        // 获取当前 t 值用于距离检查
        float sparse_min_t = sparse_dda_get_min_t(sparse_dda);
        
        // 距离检查
        if (sparse_min_t > remaining_dist || sparse_min_t > MAX_DIST) {
            return result;
        }
        
        // Sparse DDA 步进
        sparse_dda_step(sparse_dda);
    }

    return result;
}

// ==================== 带预变换射线的光线追踪（使用 sparse_index 加速）====================
// 接受已变换到局部空间的射线，避免重复变换
// 用于 LOD 系统在所有 LOD 层级都没有命中时，退回到主 page_table
//
// 参数:
//   world_ray_origin: 世界空间射线原点（用于计算最终世界坐标）
//   world_ray_dir: 世界空间射线方向
//   local_ray_origin: 已变换到局部空间的射线原点
//   local_ray_dir: 已变换到局部空间的射线方向
// 返回: RayHitResult 包含击中信息
RayHitResult trace_ray_with_local(
    vec3 world_ray_origin, 
    vec3 world_ray_dir,
    vec3 local_ray_origin, 
    vec3 local_ray_dir
) {
    RayHitResult result;
    result.hit = false;
    result.world_pos = vec3(0.0);
    result.tex_coord = vec3(0.0);
    result.sdf = 1.0;
    result.normal = vec3(0.0, 1.0, 0.0);
    result.tangent = vec3(1.0, 0.0, 0.0);

    // 使用最长边作为立方体映射基准
    float max_dim = float(u_page_table_max_dim);
    vec3 local_min = vec3(0.0);
    vec3 local_max = vec3(max_dim);  // 立方体边界

    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, local_min, local_max, tMin, tMax)) {
        return result;
    }

    // ==================== 包围盒加速结构 ====================
    float bbox_t_min, bbox_t_max;
    bool has_bbox_hit = ray_bounding_box_array_intersection(
        local_ray_origin, local_ray_dir, 
        bbox_t_min, bbox_t_max
    );
    
    vec3 traversal_origin = local_ray_origin;
    float total_t_offset = 0.0;
    
    if (has_bbox_hit) {
        // 添加安全margin避免遗漏边界体素
        float voxel_margin = 1.5;
        float effective_t_min = max(bbox_t_min - voxel_margin, tMin);
        float effective_t_max = min(bbox_t_max + voxel_margin, tMax);
        
        if (effective_t_min > effective_t_max) {
            return result;
        }
        
        if (effective_t_min > 0.0) {
            total_t_offset = effective_t_min + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
            traversal_origin = clamp(traversal_origin, vec3(0.0), vec3(max_dim));
        }
    } else {
        if (tMin > 0.0) {
            total_t_offset = tMin + DDA_EPSILON * 0.1;
            traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
        }
    }
    
    float remaining_dist = tMax - total_t_offset;
    
    // ==================== 第一级: Sparse Index DDA ====================
    ivec3 sparse_size = ivec3(u_sparse_index_size);
    SparseDDAState sparse_dda = init_sparse_dda(traversal_origin, local_ray_dir, sparse_size);

    // Sparse DDA 主循环
    for (int sparse_i = 0; sparse_i < MAX_SPARSE_STEPS; sparse_i++) {
        // 边界检查
        if (!sparse_dda_in_bounds(sparse_dda)) {
            return result;
        }
        
        // 检查 sparse_index 是否有数据
        uint sparse_value = texelFetch(sparse_index, sparse_dda.voxel, 0).r;
        
        if (sparse_value != 0u) {
            // ==================== 第二级: Page Table DDA ====================
            if (trace_sparse_block(sparse_dda.voxel, local_ray_origin, local_ray_dir, total_t_offset, result)) {
                return result; // 命中表面
            }
        }
        
        // 获取当前 t 值用于距离检查
        float sparse_min_t = sparse_dda_get_min_t(sparse_dda);
        
        // 距离检查
        if (sparse_min_t > remaining_dist || sparse_min_t > MAX_DIST) {
            return result;
        }
        
        // Sparse DDA 步进
        sparse_dda_step(sparse_dda);
    }

    return result;
}
