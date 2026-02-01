// ==================== 光线追踪函数库 ====================
// 虚拟纹理 SDF 渲染 - 非迭代解析求交
// 参考论文: https://jcgt.org/published/0011/03/06/paper-lowres.pdf
//
// 依赖:
//   - dda.glsl (提供 DDA 遍历函数和辅助函数，已包含 aabb.glsl)
//   - texture_sampling.glsl (提供 VoxelData 结构体和纹理采样函数)
//
// 注意: Godot 不支持嵌套 #include，必须在主 shader 文件中按正确顺序包含:
//   uniforms.glsl → aabb.glsl → dda.glsl → texture_sampling.glsl → ray_tracing.glsl

// ==================== 常量 ====================
const float EPSILON = 1e-6;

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

    // 计算局部空间击中位置
    vec3 local_hit_pos = data.box_min + o + best_t * d;
    
    // 计算局部空间法线
    vec3 local_normal = compute_continuous_normal_from_block(data.block_origin, local_hit_pos, data.voxel_coord);
    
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
    // 计算该 sparse block 对应的 page_table 区域
    ivec3 pt_block_min = sparse_voxel * SPARSE_BLOCK_SIZE;
    ivec3 pt_block_max = pt_block_min + ivec3(SPARSE_BLOCK_SIZE);
    
    // 限制在 page_table 范围内
    pt_block_max = min(pt_block_max, ivec3(u_page_table_size));
    
    vec3 block_min_f = vec3(pt_block_min);
    vec3 block_max_f = vec3(pt_block_max);
    
    // 计算射线与该 block 区域的交点
    float tMin, tMax;
    if (!ray_aabb_intersection(local_ray_origin, local_ray_dir, block_min_f, block_max_f, tMin, tMax)) {
        return false;
    }
    
    // 计算进入该 block 的起点
    vec3 block_origin = local_ray_origin;
    float block_t_offset = 0.0;
    if (tMin > 0.0) {
        block_t_offset = tMin + DDA_EPSILON;
        block_origin = local_ray_origin + local_ray_dir * block_t_offset;
    }
    
    // 初始化细粒度 DDA（在 page_table 空间）
    // 将 block_origin 限制在当前 block 范围内
    vec3 clamped_block_origin = clamp(block_origin, block_min_f + vec3(DDA_EPSILON), block_max_f - vec3(DDA_EPSILON));
    ivec3 pt_voxel = ivec3(floor(clamped_block_origin));
    pt_voxel = clamp(pt_voxel, pt_block_min, pt_block_max - ivec3(1));
    
    // 计算 DDA 参数
    ivec3 step = dda_compute_step(local_ray_dir);
    vec3 tDelta = dda_compute_tDelta(local_ray_dir, 1.0);
    vec3 voxelBound = vec3(pt_voxel) + vec3(greaterThan(step, ivec3(0)));
    vec3 tMaxVec = max(dda_compute_tMax(block_origin, local_ray_dir, voxelBound), vec3(0.0));
    
    // 细粒度 DDA 遍历
    for (int i = 0; i < MAX_FINE_STEPS; i++) {
        // 边界检查：是否还在当前 sparse block 范围内
        if (any(lessThan(pt_voxel, pt_block_min)) || any(greaterThanEqual(pt_voxel, pt_block_max))) {
            break; // 离开当前 sparse block，返回上层继续
        }
        
        // 检查 page_table 是否有数据
        uint page_value = texelFetch(page_table, pt_voxel, 0).r;
        if (page_value != 0u) {
            vec3 voxel_min = vec3(pt_voxel);
            vec3 voxel_max = voxel_min + vec3(1.0);
            float t_enter, t_exit;
            
            if (ray_aabb_intersection(block_origin, local_ray_dir, voxel_min, voxel_max, t_enter, t_exit)) {
                float t_start = max(t_enter, 0.0);
                vec3 hit_pos = block_origin + local_ray_dir * t_start;
                VoxelData voxel_data = sample_voxel_data(pt_voxel, hit_pos, local_ray_dir);
                
                float sdf_t;
                vec3 local_normal;
                if (intersect_voxel_sdf(voxel_data, sdf_t, local_normal)) {
                    float final_t = block_t_offset + t_start + sdf_t;
                    result.hit = true;
                    
                    // 使用原始射线起点计算世界坐标，避免精度损失
                    vec3 local_hit_pos = local_ray_origin + local_ray_dir * (total_t_offset + final_t);
                    result.world_pos = transform_position_to_world(local_hit_pos);
                    
                    // 纹理坐标
                    vec3 normalized_coord = local_hit_pos / vec3(u_page_table_size);
                    result.tex_coord = normalized_coord * 2.0 - 1.0;
                    
                    // SDF 值
                    vec3 voxel_local_hit = local_hit_pos - vec3(pt_voxel);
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
        float min_t = min(min(tMaxVec.x, tMaxVec.y), tMaxVec.z);
        
        if (tMaxVec.x <= min_t + DDA_EPSILON) {
            pt_voxel.x += step.x;
            tMaxVec.x += tDelta.x;
        }
        if (tMaxVec.y <= min_t + DDA_EPSILON) {
            pt_voxel.y += step.y;
            tMaxVec.y += tDelta.y;
        }
        if (tMaxVec.z <= min_t + DDA_EPSILON) {
            pt_voxel.z += step.z;
            tMaxVec.z += tDelta.z;
        }
    }
    
    return false;
}



// ==================== 主要求交函数 ====================
// 两级 DDA 射线求交函数（带世界变换支持）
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

    // 如果射线原点在包围盒外部，将其投影到包围盒表面
    vec3 traversal_origin = local_ray_origin;
    float total_t_offset = 0.0;
    
    if (tMin > 0.0) {
        total_t_offset = tMin + DDA_EPSILON;
        traversal_origin = local_ray_origin + local_ray_dir * total_t_offset;
    }
    
    float remaining_dist = tMax - total_t_offset;
    
    // ==================== 第一级: Sparse Index DDA ====================
    // 将射线起点转换到 sparse_index 空间（page_table 坐标 / 4）
    vec3 sparse_origin = traversal_origin / float(SPARSE_BLOCK_SIZE);
    vec3 sparse_dir = local_ray_dir; // 方向保持不变，但 tDelta 会相应缩放
    ivec3 sparse_size = ivec3(u_sparse_index_size);
    
    // 初始化 sparse DDA
    vec3 clamped_sparse_origin = clamp(sparse_origin, vec3(DDA_EPSILON), vec3(sparse_size) - vec3(DDA_EPSILON));
    ivec3 sparse_voxel = ivec3(floor(clamped_sparse_origin));
    sparse_voxel = clamp(sparse_voxel, ivec3(0), sparse_size - ivec3(1));
    
    // 计算 Sparse DDA 参数
    ivec3 sparse_step = dda_compute_step(sparse_dir);
    vec3 sparse_tDelta = dda_compute_tDelta(sparse_dir, float(SPARSE_BLOCK_SIZE));
    vec3 sparse_voxel_bound = dda_compute_voxel_bound(sparse_voxel, sparse_step, float(SPARSE_BLOCK_SIZE));
    vec3 sparse_tMaxVec = max(dda_compute_tMax(traversal_origin, sparse_dir, sparse_voxel_bound), vec3(0.0));

    // Sparse DDA 主循环
    for (int sparse_i = 0; sparse_i < MAX_SPARSE_STEPS; sparse_i++) {
        // 边界检查
        if (any(lessThan(sparse_voxel, ivec3(0))) || any(greaterThanEqual(sparse_voxel, sparse_size))) {
            return result;
        }
        
        // 检查 sparse_index 是否有数据
        uint sparse_value = texelFetch(sparse_index, sparse_voxel, 0).r;
        
        if (sparse_value != 0u) {
            // ==================== 第二级: Page Table DDA ====================
            // 该 sparse block 内有数据，进入细粒度遍历
            if (trace_sparse_block(sparse_voxel, local_ray_origin, local_ray_dir, total_t_offset, result)) {
                return result; // 命中表面
            }
        }
        
        // Sparse DDA 步进
        float sparse_min_t = min(min(sparse_tMaxVec.x, sparse_tMaxVec.y), sparse_tMaxVec.z);
        
        if (sparse_tMaxVec.x <= sparse_min_t + DDA_EPSILON) {
            sparse_voxel.x += sparse_step.x;
            sparse_tMaxVec.x += sparse_tDelta.x;
        }
        if (sparse_tMaxVec.y <= sparse_min_t + DDA_EPSILON) {
            sparse_voxel.y += sparse_step.y;
            sparse_tMaxVec.y += sparse_tDelta.y;
        }
        if (sparse_tMaxVec.z <= sparse_min_t + DDA_EPSILON) {
            sparse_voxel.z += sparse_step.z;
            sparse_tMaxVec.z += sparse_tDelta.z;
        }
        
        // 距离检查
        if (sparse_min_t > remaining_dist || sparse_min_t > MAX_DIST) {
            return result;
        }
    }

    return result;
}
