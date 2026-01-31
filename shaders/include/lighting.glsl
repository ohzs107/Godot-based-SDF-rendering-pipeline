// ==================== BSDF 光照模型函数库 ====================
// 包含 PBR 光照计算所需的所有函数
// 支持点光源、方向光源的 Cook-Torrance BRDF

// ==================== 常量 ====================
const float PI = 3.14159265359;
const float INV_PI = 0.31830988618;

// ==================== 点光源结构体 ====================
struct PointLight {
    vec3 position;      // 光源位置（世界空间）
    vec3 color;         // 光源颜色
    float intensity;    // 光源强度
    float radius;       // 光源影响半径（用于衰减）
};

// ==================== 材质结构体 ====================
struct Material {
    vec3 albedo;        // 基础颜色
    float metallic;     // 金属度 [0, 1]
    float roughness;    // 粗糙度 [0, 1]
    float ao;           // 环境光遮蔽
};

// ==================== 辅助函数 ====================

// 菲涅尔项 - Schlick 近似
vec3 fresnel_schlick(float cosTheta, vec3 F0) {
    return F0 + (1.0 - F0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

// 菲涅尔项（带粗糙度）- 用于 IBL
vec3 fresnel_schlick_roughness(float cosTheta, vec3 F0, float roughness) {
    return F0 + (max(vec3(1.0 - roughness), F0) - F0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

// 法线分布函数 (NDF) - GGX/Trowbridge-Reitz
float distribution_ggx(vec3 N, vec3 H, float roughness) {
    // 限制最小粗糙度避免数值爆炸
    float a = max(roughness * roughness, 0.001);
    float a2 = a * a;
    float NdotH = max(dot(N, H), 0.0);
    float NdotH2 = NdotH * NdotH;
    
    float num = a2;
    float denom = (NdotH2 * (a2 - 1.0) + 1.0);
    denom = PI * denom * denom + 0.0001;  // 避免除零
    
    // 限制最大值避免过亮
    return min(num / denom, 100.0);
}

// 几何函数 - Schlick-GGX
float geometry_schlick_ggx(float NdotV, float roughness) {
    float r = roughness + 1.0;
    float k = (r * r) / 8.0;
    
    float num = NdotV;
    float denom = NdotV * (1.0 - k) + k;
    
    return num / denom;
}

// 几何函数 - Smith's method
float geometry_smith(vec3 N, vec3 V, vec3 L, float roughness) {
    float NdotV = max(dot(N, V), 0.0);
    float NdotL = max(dot(N, L), 0.0);
    float ggx2 = geometry_schlick_ggx(NdotV, roughness);
    float ggx1 = geometry_schlick_ggx(NdotL, roughness);
    
    return ggx1 * ggx2;
}

// ==================== 光源衰减 ====================

// 距离衰减（物理正确的平方反比）
float attenuation_quadratic(float distance, float radius) {
    // 使用经过验证的稳定衰减公式：1.0 / (1.0 + d*d*0.1)
    float attenuation = 1.0 / (1.0 + distance * distance * 0.1);
    
    // 平滑衰减到0
    float falloff = clamp(1.0 - pow(distance / radius, 4.0), 0.0, 1.0);
    return attenuation * falloff * falloff;
}

// 简单距离衰减
float attenuation_simple(float distance, float radius) {
    return clamp(1.0 - distance / radius, 0.0, 1.0);
}

// ==================== BRDF 计算 ====================

// Cook-Torrance BRDF
// N: 法线, V: 视线方向, L: 光源方向, material: 材质参数
vec3 brdf_cook_torrance(vec3 N, vec3 V, vec3 L, Material material) {
    // 确保输入向量归一化
    N = normalize(N);
    V = normalize(V);
    L = normalize(L);
    
    // 计算点积，使用 max 避免负值导致的问题
    float NdotL = dot(N, L);
    float NdotV = dot(N, V);
    
    // 只检查光线方向，不检查视线方向
    // NdotV 可能因数值精度问题在掠射角出现微小负值
    if (NdotL <= 0.0) {
        return vec3(0.0);
    }
    
    // 对 NdotV 使用 max 而不是早期退出，避免视角相关的不连续性
    NdotV = max(NdotV, 0.001);
    
    vec3 H = normalize(V + L);
    
    // 计算基础反射率 F0
    vec3 F0 = vec3(0.04);
    F0 = mix(F0, material.albedo, material.metallic);
    
    // 限制粗糙度范围
    float roughness = clamp(material.roughness, 0.04, 1.0);
    
    // 计算各项
    float NDF = distribution_ggx(N, H, roughness);
    float G = geometry_smith(N, V, L, roughness);
    vec3 F = fresnel_schlick(max(dot(H, V), 0.0), F0);
    
    // Cook-Torrance 镜面项（增加分母epsilon避免除零）
    vec3 numerator = NDF * G * F;
    float denominator = 4.0 * NdotV * max(NdotL, 0.001);
    vec3 specular = numerator / denominator;
    
    // 限制高光强度
    specular = min(specular, vec3(10.0));
    
    // 能量守恒
    vec3 kS = F;
    vec3 kD = vec3(1.0) - kS;
    kD *= 1.0 - material.metallic;
    
    return (kD * material.albedo * INV_PI + specular) * max(NdotL, 0.0);
}

// ==================== 光照计算 ====================

// 计算单个点光源的贡献
vec3 calculate_point_light(PointLight light, vec3 world_pos, vec3 N, vec3 V, Material material) {
    vec3 L = normalize(light.position - world_pos);
    float distance = length(light.position - world_pos);
    
    // 衰减
    float attenuation = attenuation_quadratic(distance, light.radius);
    
    // 辐射度
    vec3 radiance = light.color * light.intensity * attenuation;
    
    // BRDF
    vec3 brdf = brdf_cook_torrance(N, V, L, material);
    
    return brdf * radiance;
}

// 计算漫反射光照（简单 Lambertian）
vec3 calculate_diffuse_light(vec3 light_dir, vec3 light_color, vec3 N, vec3 albedo) {
    float NdotL = max(dot(N, light_dir), 0.0);
    return albedo * light_color * NdotL * INV_PI;
}

// Half-Lambert 漫反射（柔和阴影）
vec3 calculate_half_lambert(vec3 light_dir, vec3 light_color, vec3 N, vec3 albedo) {
    float NdotL = dot(N, light_dir) * 0.5 + 0.5;
    return albedo * light_color * NdotL * NdotL;
}

// ==================== 环境光 ====================

// 简单环境光
vec3 ambient_light(vec3 albedo, float ao, vec3 ambient_color) {
    return ambient_color * albedo * ao;
}

// 基于法线的简单环境光（假天光）
vec3 ambient_sky(vec3 N, vec3 sky_color, vec3 ground_color, vec3 albedo, float ao) {
    float sky_factor = N.y * 0.5 + 0.5;
    vec3 ambient = mix(ground_color, sky_color, sky_factor);
    return ambient * albedo * ao;
}

// ==================== 伪随机数生成 ====================

// 基于时间和UV的伪随机数
float random(vec2 st, float time) {
    return fract(sin(dot(st.xy + time * 0.1, vec2(12.9898, 78.233))) * 43758.5453123);
}

// 生成随机点光源位置
vec3 random_light_position(float time, float seed, vec3 center, float range) {
    float t = time * 0.5 + seed * 100.0;
    return center + vec3(
        sin(t * 1.1 + seed) * range,
        cos(t * 0.7 + seed * 2.0) * range * 0.5 + range * 0.5,
        cos(t * 0.9 + seed * 3.0) * range
    );
}

// ==================== 便捷光照函数 ====================

// 完整的 PBR 光照计算（单点光源 + 环境光）
vec3 pbr_lighting(
    vec3 world_pos,
    vec3 N,
    vec3 V,
    Material material,
    PointLight light,
    vec3 ambient_color
) {
    // 点光源贡献
    vec3 Lo = calculate_point_light(light, world_pos, N, V, material);
    
    // 环境光
    vec3 ambient = ambient_light(material.albedo, material.ao, ambient_color);
    
    return ambient + Lo;
}

// 简单光照（用于快速预览）
vec3 simple_lighting(
    vec3 world_pos,
    vec3 N,
    vec3 albedo,
    PointLight light,
    vec3 ambient_color
) {
    vec3 L = normalize(light.position - world_pos);
    float distance = length(light.position - world_pos);
    float attenuation = attenuation_simple(distance, light.radius);
    
    // Lambertian diffuse
    float NdotL = max(dot(N, L), 0.0);
    vec3 diffuse = albedo * light.color * light.intensity * NdotL * attenuation;
    
    // 环境光
    vec3 ambient = ambient_color * albedo * 0.3;
    
    return ambient + diffuse;
}

// 带高光的简单光照
vec3 blinn_phong_lighting(
    vec3 world_pos,
    vec3 N,
    vec3 V,
    vec3 albedo,
    float shininess,
    PointLight light,
    vec3 ambient_color
) {
    vec3 L = normalize(light.position - world_pos);
    vec3 H = normalize(V + L);
    float distance = length(light.position - world_pos);
    float attenuation = attenuation_quadratic(distance, light.radius);
    
    // Diffuse
    float NdotL = max(dot(N, L), 0.0);
    vec3 diffuse = albedo * light.color * NdotL;
    
    // Specular (Blinn-Phong)
    float NdotH = max(dot(N, H), 0.0);
    float spec = pow(NdotH, shininess);
    vec3 specular = light.color * spec;
    
    // 组合
    vec3 result = (diffuse + specular) * light.intensity * attenuation;
    vec3 ambient = ambient_color * albedo * 0.2;
    
    return ambient + result;
}
