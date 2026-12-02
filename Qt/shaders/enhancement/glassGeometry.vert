#version 440
#extension GL_GOOGLE_include_directive : enable
#include "glassCommon.glsl"
layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
layout(location = 3) in vec4 model0;
layout(location = 4) in vec4 model1;
layout(location = 5) in vec4 model2;
layout(location = 6) in vec4 model3;
layout(location = 7) in vec4 state;
#ifdef RHINE_SINGLE_PASS_MOTION
layout(location = 8) in vec4 previousModel0;
layout(location = 9) in vec4 previousModel1;
layout(location = 10) in vec4 previousModel2;
layout(location = 11) in vec4 previousModel3;
#endif
layout(location = 0) out vec2 v_uv;
layout(location = 1) flat out float v_theme;
layout(location = 2) out float v_viewZ;
layout(location = 3) out float v_quality;
layout(location = 4) out vec3 v_local;
layout(location = 5) out float v_clarity;
layout(location = 6) out vec3 v_world;
layout(location = 7) out vec3 v_normal;
layout(location = 8) out float v_mode;
layout(location = 11) out vec3 v_emitter;
layout(location = 12) flat out vec3 v_localEye;
#ifdef RHINE_SINGLE_PASS_MOTION
#ifdef RHINE_METAL_MOTION
layout(location = 9) out vec4 v_currentClip;
layout(location = 10) out vec4 v_previousClip;
#else
layout(location = 9) out vec2 v_velocity;
#endif
#endif
void main() {
    mat4 model = mat4(model0, model1, model2, model3);
    vec4 world = model * vec4(position, 1.0);
    vec4 eye = g.view * world;
    gl_Position = correction * g.projection * eye;
#ifdef RHINE_SINGLE_PASS_MOTION
    // 速度用未抖动的当前/上一帧 VP，避免把采样抖动误当几何运动。
    mat4 previousModel = mat4(previousModel0, previousModel1, previousModel2, previousModel3);
#ifdef RHINE_METAL_MOTION
    v_currentClip = currentViewProjection * world;
    v_previousClip = previousViewProjection * previousModel * vec4(position, 1.0);
#else
    vec4 currentClip = correction * currentViewProjection * world;
    vec4 previousClip = correction * previousViewProjection * previousModel * vec4(position, 1.0);
    vec2 ndc = currentClip.xy / currentClip.w;
    vec2 previousNdc = previousClip.xy / previousClip.w;
    v_velocity = vec2(previousNdc.x - ndc.x, ndc.y - previousNdc.y) * 0.5;
#endif
#endif
    v_uv = uv;
    v_theme = state.z;
    v_viewZ = -eye.z;
    v_quality = state.x;
    v_local = position;
    v_clarity = state.y;
    v_world = world.xyz;
    v_normal = normalize((model * vec4(normal, 0.0)).xyz);
    v_mode = state.w;
    v_emitter = (emitterInverse * world).xyz;
    // 唱片盒使用刚体矩阵。将眼睛投影到局部基底，在整个实例中复用。
    v_localEye = transpose(mat3(model)) * (g.eye.xyz - model3.xyz);
}
