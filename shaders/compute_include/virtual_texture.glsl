// 虚拟纹理 (Virtual Texture) 库函数
// 用于 compute shader 中的 page table 和 data atlas 管理

// 检测体素是否包含表面（基于 4×4×4 邻域的 SDF 值）
// 当前 voxel 的 8 个角在 4×4×4 邻域中的索引范围：[1,2]
bool vt_detect_surface(float corner_sdf[64]) {
    int positive_count = 0;
    int negative_count = 0;
    
    // 检查 voxel 8 个角的 SDF 符号
    for (int z = 1; z <= 2; z++) {
        for (int y = 1; y <= 2; y++) {
            for (int x = 1; x <= 2; x++) {
                int idx = x + y * 4 + z * 16;
                if (corner_sdf[idx] >= 0.0) {
                    positive_count++;
                } else {
                    negative_count++;
                }
                // 如果同时存在正值和负值，说明表面穿过该体素
                if (positive_count > 0 && negative_count > 0) {
                    return true;
                }
            }
        }
    }
    return false;
}

// 分配新的 block 并写入 page table
uint vt_allocate_block(inout uint counter_value, writeonly uimage3D page_table, ivec3 voxel_coord) {
    uint new_ptr = atomicAdd(counter_value, 1);
    imageStore(page_table, voxel_coord, uvec4(new_ptr));
    return new_ptr;
}

// 计算 block 在 atlas 中的 3D 坐标
ivec3 vt_get_block_origin(uint block_ptr, uint atlas_size, uint block_size) {
    int phys = int(block_ptr) - 1;  // id 0 保留为空
    if (phys < 0) return ivec3(-1);
    
    int blocks_per_axis = int(atlas_size) / int(block_size);
    int blocks_per_slice = blocks_per_axis * blocks_per_axis;
    
    int bz = phys / blocks_per_slice;
    int rem = phys % blocks_per_slice;
    int by = rem / blocks_per_axis;
    int bx = rem % blocks_per_axis;
    
    return ivec3(bx, by, bz) * int(block_size);
}

// 写入 SDF 值到 atlas
bool vt_write_atlas(writeonly image3D data_atlas, ivec3 block_origin, ivec3 local_offset, 
                    float sdf_value, uint atlas_size) {
    ivec3 physical_pos = block_origin + local_offset;
    
    // 边界检查
    if (any(greaterThanEqual(physical_pos, ivec3(atlas_size)))) {
        return false;
    }
    
    imageStore(data_atlas, physical_pos, vec4(sdf_value));
    return true;
}

// 处理单个顶点的 atlas 写入（适用于 4×4×4 线程组）
void vt_process_vertex(uint block_ptr, ivec3 local_offset, float sdf_value,
                       writeonly image3D data_atlas, uint atlas_size, uint block_size) {
    if (block_ptr == 0) return;
    
    ivec3 block_origin = vt_get_block_origin(block_ptr, atlas_size, block_size);
    if (block_origin.x < 0) return;
    
    vt_write_atlas(data_atlas, block_origin, local_offset, sdf_value, atlas_size);
}
