// ==================== 纹理采样函数库 ====================
// 虚拟纹理 SDF 数据采样与法线计算
//
// 依赖:
//   - uniforms.glsl (提供 u_atlas_size, u_block_size, page_table, data_atlas)
//
// 注意: Godot 不支持嵌套 #include，必须在主 shader 文件中按正确顺序包含

// ==================== 结构体 ====================

struct VoxelData {
    float sdf[8];
    vec3 box_min;
    vec3 hit_pos;
    vec3 ray_dir;
    ivec3 block_origin;
    ivec3 voxel_coord;
};

// ==================== 工具函数 ====================

// 从 block_ptr 计算 atlas 中的 block 起始坐标
// block_ptr: page_table 中的值（0 = 空，>0 = 有效）
// 返回: block 在 atlas 中的起始坐标（若无效则返回 ivec3(-1)）
ivec3 block_ptr_to_origin(uint block_ptr) {
    if (block_ptr == 0u) return ivec3(-1);
    int phys = int(block_ptr) - 1;
    int blocks_per_axis = int(u_atlas_size) / int(u_block_size);
    int blocks_per_slice = blocks_per_axis * blocks_per_axis;
    return ivec3(
        phys % blocks_per_axis,
        (phys / blocks_per_axis) % blocks_per_axis,
        phys / blocks_per_slice
    ) * int(u_block_size);
}

// 8个角点偏移（用于 SDF 采样）
const ivec3 CORNER_OFFSETS[8] = ivec3[8](
    ivec3(0,0,0), ivec3(1,0,0), ivec3(0,1,0), ivec3(1,1,0),
    ivec3(0,0,1), ivec3(1,0,1), ivec3(0,1,1), ivec3(1,1,1)
);

// 采样 block 的 8 个角点 SDF 值到数组
void sample_block_sdf(ivec3 block_origin, out float sdf[8]) {
    ivec3 base_offset = block_origin + ivec3(1, 1, 1);
    vec3 atlas_scale = 1.0 / vec3(u_atlas_size);
    for (int i = 0; i < 8; i++) {
        sdf[i] = textureLod(data_atlas, (vec3(base_offset + CORNER_OFFSETS[i]) + 0.5) * atlas_scale, 0.0).r;
    }
}

// ==================== 采样函数 ====================

// 从 data_atlas 中采样 voxel 的八个角 SDF 值
VoxelData sample_voxel_data(ivec3 voxel_coord, vec3 hit_pos, vec3 ray_dir) {
    VoxelData data;
    data.box_min = vec3(voxel_coord);
    data.hit_pos = hit_pos;
    data.ray_dir = ray_dir;
    data.voxel_coord = voxel_coord;

    uint block_ptr = texelFetch(page_table, voxel_coord, 0).r;
    data.block_origin = block_ptr_to_origin(block_ptr);
    sample_block_sdf(data.block_origin, data.sdf);

    return data;
}

// 从 atlas 采样并计算 voxel 中心梯度
vec3 sample_and_compute_gradient(ivec3 atlas_base, vec3 atlas_scale) {
    float s[8];
    for (int i = 0; i < 8; i++) {
        s[i] = textureLod(data_atlas, (vec3(atlas_base + CORNER_OFFSETS[i]) + 0.5) * atlas_scale, 0.0).r;
    }
    
    // k 系数
    float k1 = s[1] - s[0];
    float k2 = s[2] - s[0];
    float k3 = s[3] - s[2] - s[1] + s[0];
    float k4 = s[4] - s[0];
    float k5 = s[5] - s[4] - s[1] + s[0];
    float k6 = s[6] - s[4] - s[2] + s[0];
    float k7 = s[7] - s[6] - s[5] + s[4] - s[3] + s[2] + s[1] - s[0];
    
    // 在 voxel 中心 (0.5, 0.5, 0.5) 计算梯度
    return vec3(
        k1 + 0.5 * (k3 + k5) + 0.25 * k7,
        k2 + 0.5 * (k3 + k6) + 0.25 * k7,
        k4 + 0.5 * (k5 + k6) + 0.25 * k7
    );
}

// 使用 4×4×4 邻域数据计算连续法线（论文 Section 3.2 Dual-Voxel 方法）
vec3 compute_continuous_normal_from_block(ivec3 block_origin, vec3 local_hit_pos, ivec3 voxel_coord) {
    vec3 dual_pos = local_hit_pos - 0.5;
    ivec3 base_dual_cell = ivec3(floor(dual_pos));
    vec3 frac = clamp(dual_pos - vec3(base_dual_cell), vec3(0.0), vec3(1.0));
    
    vec3 atlas_scale = 1.0 / vec3(u_atlas_size);
    ivec3 center_base = block_origin + ivec3(1);  // 当前 voxel 的 atlas 基址
    
    // 计算 8 个 dual grid 顶点的梯度
    // 每个顶点对应 base_dual_cell + CORNER_OFFSETS[i]
    // rel_offset = dual_vertex_voxel - voxel_coord
    // base_in_block = rel_offset + ivec3(1)
    
    vec3 gradients[8];
    
    // 顶点 0: offset (0,0,0)
    ivec3 rel0 = base_dual_cell - voxel_coord;
    ivec3 base0 = rel0 + ivec3(1);
    gradients[0] = (all(greaterThanEqual(base0, ivec3(0))) && all(lessThanEqual(base0, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base0, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 1: offset (1,0,0)
    ivec3 rel1 = base_dual_cell + ivec3(1,0,0) - voxel_coord;
    ivec3 base1 = rel1 + ivec3(1);
    gradients[1] = (all(greaterThanEqual(base1, ivec3(0))) && all(lessThanEqual(base1, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base1, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 2: offset (0,1,0)
    ivec3 rel2 = base_dual_cell + ivec3(0,1,0) - voxel_coord;
    ivec3 base2 = rel2 + ivec3(1);
    gradients[2] = (all(greaterThanEqual(base2, ivec3(0))) && all(lessThanEqual(base2, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base2, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 3: offset (1,1,0)
    ivec3 rel3 = base_dual_cell + ivec3(1,1,0) - voxel_coord;
    ivec3 base3 = rel3 + ivec3(1);
    gradients[3] = (all(greaterThanEqual(base3, ivec3(0))) && all(lessThanEqual(base3, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base3, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 4: offset (0,0,1)
    ivec3 rel4 = base_dual_cell + ivec3(0,0,1) - voxel_coord;
    ivec3 base4 = rel4 + ivec3(1);
    gradients[4] = (all(greaterThanEqual(base4, ivec3(0))) && all(lessThanEqual(base4, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base4, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 5: offset (1,0,1)
    ivec3 rel5 = base_dual_cell + ivec3(1,0,1) - voxel_coord;
    ivec3 base5 = rel5 + ivec3(1);
    gradients[5] = (all(greaterThanEqual(base5, ivec3(0))) && all(lessThanEqual(base5, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base5, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 6: offset (0,1,1)
    ivec3 rel6 = base_dual_cell + ivec3(0,1,1) - voxel_coord;
    ivec3 base6 = rel6 + ivec3(1);
    gradients[6] = (all(greaterThanEqual(base6, ivec3(0))) && all(lessThanEqual(base6, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base6, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);
    
    // 顶点 7: offset (1,1,1)
    ivec3 rel7 = base_dual_cell + ivec3(1,1,1) - voxel_coord;
    ivec3 base7 = rel7 + ivec3(1);
    gradients[7] = (all(greaterThanEqual(base7, ivec3(0))) && all(lessThanEqual(base7, ivec3(int(u_block_size) - 2))))
        ? sample_and_compute_gradient(block_origin + base7, atlas_scale)
        : sample_and_compute_gradient(center_base, atlas_scale);

    // 三线性插值 8 个梯度
    vec3 g00 = mix(gradients[0], gradients[1], frac.x);
    vec3 g10 = mix(gradients[2], gradients[3], frac.x);
    vec3 g01 = mix(gradients[4], gradients[5], frac.x);
    vec3 g11 = mix(gradients[6], gradients[7], frac.x);
    
    vec3 g0 = mix(g00, g10, frac.y);
    vec3 g1 = mix(g01, g11, frac.y);
    
    vec3 final_gradient = mix(g0, g1, frac.z);

    float len = length(final_gradient);
    return (len < 1e-6) ? vec3(0.0, 1.0, 0.0) : final_gradient / len;
}
