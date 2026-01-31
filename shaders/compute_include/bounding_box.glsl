// 包围盒 (Bounding Box) 库函数
// 用于 compute shader 中的包围盒计算和管理

// 初始化包围盒计数器（仅在第一个 workgroup 的第一个线程执行）
void bbox_init_counter(inout uint bbox_count, uvec3 workgroup_id, uint initial_count) {
    if (all(equal(workgroup_id, uvec3(0)))) {
        bbox_count = initial_count;
    }
}

// 使用原子操作扩展全局包围盒（默认索引0和边距1）
void bbox_atomic_expand_default(inout ivec4 bbox_data[2], ivec3 voxel_coord) {
    atomicMin(bbox_data[0].x, voxel_coord.x - 1);
    atomicMin(bbox_data[0].y, voxel_coord.y - 1);
    atomicMin(bbox_data[0].z, voxel_coord.z - 1);
    atomicMax(bbox_data[1].x, voxel_coord.x + 2);
    atomicMax(bbox_data[1].y, voxel_coord.y + 2);
    atomicMax(bbox_data[1].z, voxel_coord.z + 2);
}

// 检查点是否在包围盒内
bool bbox_contains_point(ivec3 bb_min, ivec3 bb_max, ivec3 point) {
    return all(greaterThanEqual(point, bb_min)) && all(lessThan(point, bb_max));
}

// 计算包围盒体积
int bbox_volume(ivec3 bb_min, ivec3 bb_max) {
    ivec3 size = bb_max - bb_min;
    return size.x * size.y * size.z;
}

// 检查两个包围盒是否相交
bool bbox_intersects(ivec3 a_min, ivec3 a_max, ivec3 b_min, ivec3 b_max) {
    return all(lessThan(a_min, b_max)) && all(greaterThan(a_max, b_min));
}

// 合并两个包围盒
void bbox_merge(inout ivec3 a_min, inout ivec3 a_max, ivec3 b_min, ivec3 b_max) {
    a_min = min(a_min, b_min);
    a_max = max(a_max, b_max);
}
