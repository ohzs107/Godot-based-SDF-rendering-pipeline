# Copilot Instructions for Customized Render Pipeline

## Project Overview

This is a **Godot 4.5** project implementing a custom render pipeline using low-level Vulkan-style rendering through `RenderingDevice`. It demonstrates sparse voxel rendering with a virtual texture (page table) system and compute shaders for SDF generation.

## Architecture

### Core Components

- **[scripts/customized_pipeline.gd](../scripts/customized_pipeline.gd)** - Main `CompositorEffect` subclass that orchestrates the entire render pipeline:
  - Manages GPU resources (textures, buffers, shaders, pipelines)
  - Implements virtual texturing with a page table indirection system
  - Dispatches compute shaders before rasterization
  - Uses push constants to share parameters between CPU and GPU

- **[shaders/compute_sdf.glsl](../shaders/compute_sdf.glsl)** - Compute shader that:
  - Generates SDF data per-voxel in virtual space
  - Allocates physical atlas blocks on-demand via atomic counter
  - Writes page table entries for virtual-to-physical mapping
  - Stores 4×4×4 neighborhood data per block for boundary handling

- **[shaders/triangle.glsl](../shaders/triangle.glsl)** - Vertex/fragment shader that:
  - Renders a fullscreen triangle in NDC
  - Uses 3D-DDA traversal + analytic cubic solver for voxel intersection (SVS+A method)
  - Implements dual-voxel normal interpolation for C⁰ continuous normals
  - Uses 4×4×4 block data for seamless boundary handling
  - Implements Blinn-Phong shading with Half-Lambert diffuse

### Rendering Algorithm (Based on JCGT 2022 Paper)

The fragment shader implements the **SVS + Analytic** method from "Ray Tracing of Signed Distance Function Grids" (Hansson-Söderlund et al.):

1. **3D-DDA Traversal**: Steps through voxels along the ray using digital differential analyzer
2. **Surface Detection**: Checks if iso-level 0.5 lies between min/max corner values  
3. **Analytic Intersection**: Solves cubic polynomial (Equations 3, 6-7 from paper) using Cardano's formula
4. **Continuous Normals**: Uses dual-voxel interpolation (Section 3.2) - computes analytic gradient in 8 neighboring voxels and trilinearly interpolates

### Data Flow

```
Compute Shader → Page Table (uimage3D) + Data Atlas (image3D)
                           ↓
Fragment Shader ← samples via page_table indirection → final color
```

## Key Patterns

### RenderingDevice Resource Management
Resources are created in `_initialize_rendering()` and freed in `_notification(NOTIFICATION_PREDELETE)`. Always check `.is_valid()` before freeing:
```gdscript
if texture_3d.is_valid():
    rd.free_rid(texture_3d)
```

### Push Constants Structure
Both shaders share identical push constant layout (32 bytes):
```glsl
layout(push_constant) uniform PushConstants {
    vec4 packed0;   // x=time, y=aspect, z/w=padding
    uvec4 packed1;  // x=atlas_size, y=virtual_size, z=block_size, w=padding
} params;
```
Build on CPU with `PackedFloat32Array` + `PackedInt32Array` → `to_byte_array()`.

### Uniform Binding Differences
- **Compute shaders**: Use `UNIFORM_TYPE_IMAGE` for read/write textures
- **Fragment shaders**: Use `UNIFORM_TYPE_SAMPLER_WITH_TEXTURE` with `[sampler_rid, texture_rid]`

### Virtual Texturing Convention
- Page table entry `0` = unmapped (empty)
- Entry `N` = physical block index `N-1`
- Block linearization: `bx + by * blocks_per_axis + bz * blocks_per_axis²`

## Development Notes

- **Running**: Open in Godot 4.5+, main scene has a `Camera3D` with the `Compositor` attached
- **Shader edits**: `.glsl` files are compiled to SPIR-V automatically by Godot's import system
- **Editor plugin** in `addons/customized_pipeline_preview/` provides an overlay panel (currently placeholder)

## File Conventions

| Path | Purpose |
|------|---------|
| `scripts/*.gd` | GDScript logic (use `@tool` for editor execution) |
| `shaders/*.glsl` | Combined GLSL with `#[vertex]`, `#[fragment]`, or `#[compute]` markers |
| `addons/*/plugin.cfg` | Editor plugin manifest |
