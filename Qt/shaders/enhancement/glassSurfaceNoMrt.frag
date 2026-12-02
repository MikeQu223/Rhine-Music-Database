// 无 MRT 变体（OpenGL 或无运动矢量消费者时的紧凑管线）：不声明 location=1 输出。
#version 440
#extension GL_GOOGLE_include_directive : enable
#define RHINE_SURFACE_FRAGMENT
#include "glassCommon.glsl"
layout(location = 0) in vec2 v_uv;
layout(location = 1) flat in float v_theme;
layout(location = 2) in float v_viewZ;
layout(location = 3) in float v_quality;
layout(location = 4) in vec3 v_local;
layout(location = 5) in float v_clarity;
layout(location = 6) in vec3 v_world;
layout(location = 7) in vec3 v_normal;
layout(location = 8) in float v_mode;
layout(std140, binding = 1) uniform SurfaceBlock {
    Surface m;
};
layout(binding = 2) uniform sampler2D surfaceAtlas;
layout(binding = 3) uniform sampler3D lightAtlas;
layout(binding = 4) uniform sampler2D label;
layout(binding = 5) uniform sampler2D cover;
layout(binding = 6) uniform sampler2D glassBackdrop;
layout(location = 0) out vec4 fragColor;
void main() {
    if (m.flags.x >= 13.0) {
        fragColor = glassSurface(m, label, cover, glassBackdrop, v_uv, v_normal, v_world, v_viewZ, v_clarity,
                                 v_local, v_quality);
        if (normalParams.w > 0.5 && m.flags.x != 15.0) {
            float depth = glassSceneDepth(v_viewZ);
            fragColor.a = m.flags.x == 16.0 ? -depth : depth;
        }
        return;
    }
    if (m.flags.x == 12.0) {
        vec2 indexUvFw = fwidth(v_uv);
        vec2 digitBaseUv = vec2((v_uv.x - 0.26) / (0.18 * 10.0), 1.0 - (v_uv.y - 0.24) / 0.52);
        fragColor = archiveIndexColor(label, v_quality, v_clarity, v_theme, v_uv, indexUvFw,
                                      dFdx(digitBaseUv), dFdy(digitBaseUv), m.color.a);
        if (fragColor.a < 0.003) {
            discard;
        }
        return;
    }
    if (m.flags.x == 11.0) {
        fragColor = archiveHudColor(label, v_quality, v_theme, v_uv, m.color.a);
        if (v_quality < 0.0 || fragColor.a < 0.003) {
            discard;
        }
        return;
    }
    if (m.flags.x == 10.0) {
        if (v_quality < 0.0) {
            discard;
        }
        fragColor = glassSpineColor(label, v_quality, v_theme, v_clarity, v_uv, v_normal, v_world, v_viewZ,
                                    v_mode);
        if (normalParams.w > 0.5) {
            fragColor.a = glassSceneDepth(v_viewZ);
        }
        return;
    }
    vec3 color = mix(m.color.rgb, m.darkColor.rgb, v_theme) * 0.8 + vec3(0.32);
    vec3 n = normalize(v_normal);
    vec3 v = normalize(g.eye.xyz - v_world);
    vec3 l = normalize(vec3(0.28, 0.52, 0.81));
    float ndl = max(dot(n, l), 0.0);
    float spec = pow(max(dot(n, normalize(l + v)), 0.0), mix(20.0, 90.0, 0.15)) * mix(0.18, 0.85, 0.15);
    color = color * (0.55 + 0.45 * ndl) + vec3(spec);
    color = mix(color, g.fogColor.xyz, smoothstep(g.fog.x, g.fog.y, v_viewZ));
    fragColor = vec4(color, normalParams.w > 0.5 && m.flags.w > 0.5 ? glassSceneDepth(v_viewZ) : m.color.a);
}
