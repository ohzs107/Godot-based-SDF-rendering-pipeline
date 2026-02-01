//    Cache bust: 2024-06-10 - force recompile
#[vertex] 
#version 450
  
  
#include "include/uniforms.glsl"
#include "include/matrix_buffer.glsl"
#include "include/transform.glsl"

// 包围盒顶点输入（page_table 局部空间坐标，由 GPU 端变换到裁剪空间）
layout(location = 0) in vec3 inPosition;
layout(location = 0) out vec3 fragWorldPos;  // 传递世界空间位置，在片段着色器中计算无畸变 UV
layout(location = 1) out vec3 fragRayOrigin;

void main() {
    // inPosition 是 page_table 局部空间坐标 [0, page_table_size]
    // 先变换到世界空间
    vec3 world_pos = transform_position_to_world(vec3(inPosition.x, inPosition.y, inPosition.z));
    
    // 世界空间 -> 相机空间
    mat4 view_matrix = get_world_to_camera_matrix();
    vec4 view_pos = view_matrix * vec4(world_pos, 1.0);
    
    // 相机空间 -> 裁剪空间（Vulkan 风格透视投影）
    float near = u_near_plane/10;
    float far = u_far_plane;
    float tan_half_fov = tan(u_fov * 0.5);
    
    // 相机看向 -Z，view_pos.z < 0 表示物体在相机前方
    // w = -view_pos.z（正值，用于透视除法）
    float w = -view_pos.z;
    
    // 裁剪空间坐标（透视除法前）
    vec4 clip_pos;
    clip_pos.x = view_pos.x / (tan_half_fov * u_aspect);
    clip_pos.y = view_pos.y / tan_half_fov;
    
    // Godot 4.3+ 使用反向深度缓冲区（reversed-z）
    // Vulkan NDC: z ∈ [0, 1]，其中近平面 = 1.0，远平面 = 0.0
    //
    // 标准 reversed-Z 透视投影：
    //   z_ndc = clip_pos.z / clip_pos.w = near / w
    clip_pos.z = near;
    clip_pos.w = w;
    
    gl_Position = clip_pos;
    
    // 传递世界空间位置到片段着色器
    fragWorldPos = world_pos;
    fragRayOrigin = u_cam_pos;
}

#[fragment]

#version 450


layout(location = 0) in vec3 fragWorldPos;  // 世界空间位置（透视正确插值）
layout(location = 1) in vec3 fragRayOrigin;
layout(location = 0) out vec4 outColor;

#include "include/uniforms.glsl"
#include "include/matrix_buffer.glsl"
#include "include/transform.glsl"
#include "include/aabb.glsl"
#include "include/dda.glsl"
#include "include/texture_sampling.glsl"
#include "include/ray_tracing.glsl"
#include "include/lighting.glsl"
#include "include/debug.glsl"


// ==================== 光源配置 ====================

// 创建固定位置的点光源
PointLight create_fixed_light() {
    PointLight light;
    light.position = vec3(1.3, 1.3, 1.3);   // 固定世界坐标
    light.color = vec3(1.0, 1.0, 1.0);      // 白色光源
    light.intensity = 10.0;                 // 光强
    light.radius = 20.0;                     // 影响范围
    return light;
}

// 射线与球体求交
float ray_sphere_intersect(vec3 ro, vec3 rd, vec3 center, float radius) {
    vec3 oc = ro - center;
    float a = dot(rd, rd);
    float b = 2.0 * dot(oc, rd);
    float c = dot(oc, oc) - radius * radius;
    float discriminant = b * b - 4.0 * a * c;
    
    if (discriminant < 0.0) return -1.0;
    
    float t1 = (-b - sqrt(discriminant)) / (2.0 * a);
    float t2 = (-b + sqrt(discriminant)) / (2.0 * a);
    
    return (t1 > 0.0) ? t1 : (t2 > 0.0) ? t2 : -1.0;
}

void main() {
    // 使用从 Push Constants 传入的精确视口尺寸
    // 视口尺寸存储在 Camera 结构的 w 分量中
    float viewport_width = u_viewport_width;
    float viewport_height = u_viewport_height;
    
    // 计算精确的无畸变UV坐标 [0,1]
    vec2 fragUV = vec2(
        gl_FragCoord.x / viewport_width,
        gl_FragCoord.y / viewport_height
    );
    
    // 使用精确的UV计算射线方向
    vec3 rd_local = get_ray_direction(fragUV);
    vec3 rd = get_camera_to_world_rotation() * rd_local;
    
    RayHitResult hit = trace_ray(fragRayOrigin, rd);
    
   
    /* outColor = vec4(vec2(fragUV),0.0, 1.0) ; */
    outColor = vec4(0.0, 0.0, 0.0, 0.0) ;

    
    float closest_t = 1e10;
    
    // 渲染 SDF 击中
    if (hit.hit) {
        float sdf_t = length(hit.world_pos - fragRayOrigin);
        if (sdf_t < closest_t) {
            closest_t = sdf_t;
            
            // 准备材质数据
            Material mat;
            mat.albedo = vec3(0.7, 0.6, 0.5);
            /* vec3 pos_color = hit.tex_coord * 0.5 + 0.5;
            mat.albedo = mix(mat.albedo, pos_color, 0.3); */
            
            mat.metallic = 0.0;
            mat.roughness = 0.4;
            mat.ao = 1.0;
            
            // 准备光源 - 使用物体相对位置
            PointLight light = create_fixed_light();
            vec3 ambient_color = vec3(0.05);
            
            // 计算向量
            vec3 N = normalize(hit.normal);
            vec3 V = normalize(-rd); // 视线方向 = -射线方向
            
            // 光线方向：从表面点指向光源
            vec3 toLight = light.position - hit.world_pos;
            float distance = length(toLight);
            vec3 L = toLight / distance;
            
            // 使用完整的 PBR 光照模型
            vec3 final_color = pbr_lighting(
                hit.world_pos,
                N,
                V,
                mat,
                light,
                ambient_color
            );
            
            // Gamma 校正
            final_color = pow(final_color, vec3(1.0/2.2));
            
             outColor =  vec4(final_color, 1.0);
        }
    } 
    
    // 渲染世界变换的线框立方体（使用debug函数库处理变换）
    /* float wireframe_hit = debug_wireframe_cube_transformed(fragRayOrigin, rd, 0.2);
    if (wireframe_hit > 0.5) {
        outColor = vec4(0.0, 1.0, 0.0, 1.0);  // 绿色线框
    }
    
    // 渲染 BoundingBox 队列（橙色线框）
    uint bbox_count = bounding_box_array.bbox_count;
    for (uint i = 0u; i < min(bbox_count, 10u); i++) {
        // 每个包围盒占用2个ivec4：[bb_min, bb_max]
        uint base_idx = i * 2u;
        
        vec3 bb_min = vec3(bounding_box_array.bbox_data[base_idx].xyz);
        vec3 bb_max = vec3(bounding_box_array.bbox_data[base_idx + 1u].xyz);
        
        // 使用带世界变换的 AABB 线框渲染（坐标为 page_table 局部空间）
        float bbox_hit = debug_wireframe_aabb_transformed(bb_min, bb_max, fragRayOrigin, rd, 0.2);
        if (bbox_hit > 0.5) {
           outColor = vec4(1.0, 0.5, 0.0, 1.0);  // 橙色包围盒线框
        }
    } */
    
    // 世界原点红球
    /* float sphere_t = ray_sphere_intersect(fragRayOrigin, rd, vec3(0.0), 0.1);
    if (sphere_t > 0.0 && sphere_t < closest_t) {
        outColor = vec4(1.0, 0.0, 0.0, 1.0);
    } */
    
}