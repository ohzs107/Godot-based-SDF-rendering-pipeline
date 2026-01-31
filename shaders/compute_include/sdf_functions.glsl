// SDF (Signed Distance Function) 库函数
// 用于 compute shader 中的 SDF 计算

// SDF 函数：球体
float sdf_sphere(vec3 pos, vec3 center, float radius) {
    return length(pos - center) - radius;
}

// SDF 函数：实心立方体
float sdf_box(vec3 pos, vec3 center, vec3 size) {
    vec3 d = abs(pos - center) - size * 0.5;
    return length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0);
}

// SDF 函数：立方体边框（空心立方体）
float sdf_box_frame(vec3 pos, vec3 center, vec3 size, float thickness) {
    // 计算到实心立方体表面的距离
    vec3 d = abs(pos - center) - size * 0.5;
    float box_sdf = length(max(d, 0.0)) + min(max(d.x, max(d.y, d.z)), 0.0);
    
    // 计算到内部空洞的距离
    vec3 inner_size = size * 0.5 - vec3(thickness);
    vec3 inner_d = abs(pos - center) - inner_size;
    float inner_box_sdf = length(max(inner_d, 0.0)) + min(max(inner_d.x, max(inner_d.y, inner_d.z)), 0.0);
    
    // 边框SDF = max(外部距离, -内部距离)
    return max(box_sdf, -inner_box_sdf);
}

// SDF 函数：圆环 (Torus)
float sdf_torus(vec3 pos, vec3 center, float major_radius, float minor_radius) {
    vec3 p = pos - center;
    vec2 q = vec2(length(p.xz) - major_radius, p.y);
    return length(q) - minor_radius;
}

// SDF 函数：圆柱
float sdf_cylinder(vec3 pos, vec3 center, float radius, float height) {
    vec3 p = pos - center;
    vec2 d = abs(vec2(length(p.xz), p.y)) - vec2(radius, height * 0.5);
    return min(max(d.x, d.y), 0.0) + length(max(d, 0.0));
}

// 并集 (Union)
float sdf_union(float d1, float d2) {
    return min(d1, d2);
}

// 交集 (Intersection)
float sdf_intersection(float d1, float d2) {
    return max(d1, d2);
}

// 差集 (Subtraction)
float sdf_subtraction(float d1, float d2) {
    return max(d1, -d2);
}

// 平滑并集 (Smooth Union)
float sdf_smooth_union(float d1, float d2, float k) {
    float h = clamp(0.5 + 0.5 * (d2 - d1) / k, 0.0, 1.0);
    return mix(d2, d1, h) - k * h * (1.0 - h);
}
