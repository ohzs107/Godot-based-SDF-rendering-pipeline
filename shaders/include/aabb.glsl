// ==================== AABB 射线交点计算 ====================
// 轴对齐包围盒（Axis-Aligned Bounding Box）与射线的交点计算
//
// 使用 slab method 计算射线与 AABB 的进入和离开点
// 参考: https://tavianator.com/fast-branchless-raybounding-box-intersections/

// 计算射线与 AABB 的交点
// ro: 射线原点
// rd: 射线方向（需要归一化）
// box_min: AABB 最小角点
// box_max: AABB 最大角点
// tMin: 输出 - 射线进入 AABB 的 t 值
// tMax: 输出 - 射线离开 AABB 的 t 值
// 返回: 是否相交
bool ray_aabb_intersection(vec3 ro, vec3 rd, vec3 box_min, vec3 box_max, out float tMin, out float tMax) {
    vec3 invRd = 1.0 / rd;
    vec3 t0 = (box_min - ro) * invRd;
    vec3 t1 = (box_max - ro) * invRd;
    vec3 tmin = min(t0, t1);
    vec3 tmax = max(t0, t1);
    tMin = max(max(tmin.x, tmin.y), tmin.z);
    tMax = min(min(tmax.x, tmax.y), tmax.z);
    return tMax >= tMin && tMax > 0.0;
}

// 简化版本：仅检查是否相交，不返回 t 值
bool ray_aabb_test(vec3 ro, vec3 rd, vec3 box_min, vec3 box_max) {
    float tMin, tMax;
    return ray_aabb_intersection(ro, rd, box_min, box_max, tMin, tMax);
}

// 获取射线进入 AABB 的点
vec3 ray_aabb_entry_point(vec3 ro, vec3 rd, vec3 box_min, vec3 box_max) {
    float tMin, tMax;
    if (ray_aabb_intersection(ro, rd, box_min, box_max, tMin, tMax)) {
        return ro + rd * max(tMin, 0.0);
    }
    return ro; // 未相交时返回原点
}
