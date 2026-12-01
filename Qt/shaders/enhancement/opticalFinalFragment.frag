#version 440
#extension GL_GOOGLE_include_directive : enable
#include "opticalCommon.glsl"
layout(binding = 2) uniform sampler2D color;
layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 fragColor;
// 九点柔化的权重与归一（A07 评估结论）：中心 4、上下左右 2、四个对角 1，
// 权重和 = 4 + 4*2 + 4*1 = 16，末尾统一 /16，即二项核 [1 2 1; 2 4 2; 1 2 1]/16。均值保持 1，
// 所以它只做模糊，不会整体提亮。
//
// tap 半径 k = 1 + 6*distanceFromFocus*soften，取值 [1, 7] texel：
//   · soften == 0（g.clip.z == 1 即 detail 关，或 g.viewport.w == 1 即查看封面页）时，
//     k 仍然是 1，九次采样落在 ±1 texel 的九个**不同** texel 上；
//   · distanceFromFocus == 0（画面中部 |y-0.52| <= 0.05 那条带）时同样只是 k == 1。
// 不存在“某个因子为 0 → 九个 tap 采同一个 texel → 只采一次即可”的退化：
// 把九次采样折成一次会丢掉常驻的 3×3 二项模糊，直接改画面。
vec4 effect() {
    float theme = g.viewport.z;
    // 在已有合成中完成轻量边缘柔化，不增加渲染目标或单独的全屏模糊通道。
    float distanceFromFocus = smoothstep(0.05, 0.48, abs(v_uv.y - 0.52));
    float soften = (1.0 - g.clip.z) * (1.0 - g.viewport.w) * (1.0 - backend.w);
    vec2 texel = (1.0 + 6.0 * distanceFromFocus * soften) / vec2(textureSize(color, 0));
    vec3 center = texture(color, rtUV(v_uv)).rgb;
    vec3 hdr = center * 4.0;
    vec3 neighbors = texture(color, rtUV(v_uv + vec2(texel.x, 0.0))).rgb;
    neighbors += texture(color, rtUV(v_uv - vec2(texel.x, 0.0))).rgb;
    neighbors += texture(color, rtUV(v_uv + vec2(0.0, texel.y))).rgb;
    neighbors += texture(color, rtUV(v_uv - vec2(0.0, texel.y))).rgb;
    hdr += neighbors * 2.0;
    hdr += texture(color, rtUV(v_uv + texel)).rgb;
    hdr += texture(color, rtUV(v_uv - texel)).rgb;
    hdr += texture(color, rtUV(v_uv + vec2(texel.x, -texel.y))).rgb;
    hdr += texture(color, rtUV(v_uv + vec2(-texel.x, texel.y))).rgb;
    hdr /= 16.0;
    // 浏览歌单时逐渐恢复原始采样，保留远近架位上细小文字的笔画。
    float overview = normalParams.y;
    hdr = mix(hdr, center, overview);
    vec3 rgb = outputColor(aces(hdr, mix(0.76, 0.98, theme)));
    float shade = g.clip.z;
    if (g.viewport.w < 0.5 && g.clip.w < 0.5 && backend.w < 0.5) {
        vec3 paper = mix(vec3(222, 219, 215) / 255, vec3(17, 24, 27) / 255, theme);
        float top = mix(.72 * (1 - saturate(v_uv.y / .50)), .82 * (1 - saturate(v_uv.y / .36)), theme);
        rgb = mix(rgb, mix(vec3(224, 221, 216) / 255, paper, theme), top * (1 - shade) * (1.0 - overview));
        float bottom = mix(.72, .84, theme) * (1 - saturate((1 - v_uv.y) / .35));
        rgb = mix(rgb, paper, bottom * (1 - shade) * (1.0 - overview));
        float radius = length((v_uv - vec2(.42, .47)) / vec2(.58, .53)) / sqrt(2.0);
        float darkRadius = length((v_uv - vec2(.48, .48)) / vec2(.58, .53)) / sqrt(2.0);
        float edge = mix(.19 * saturate((radius - .32) / (.85 - .32)),
                         .48 * saturate((darkRadius - .42) / (.90 - .42)), theme);
        rgb = mix(rgb, paper, edge * (1 - shade) * (1.0 - overview));
        float side = v_uv.x < .59   ? mix(0.0, .2, saturate((v_uv.x - .4) / .19))
                     : v_uv.x < .68 ? mix(.2, .92, (v_uv.x - .59) / .09)
                                    : mix(.92, 1.0, (v_uv.x - .68) / .32);
        rgb = mix(rgb, paper, side * shade);
    }
    // 手机控制面板：上缘渐变过渡到下部亚克力，场景只在面板内被磨砂。
    // backend = (Y 翻转, 面板顶, 过渡高度, 手机布局)；桌面布局不进入本分支。
    if (backend.w > 0.5 && backend.y > 0.0) {
        float transition = max(backend.z, .001);
        float fade = smoothstep(backend.y - transition, backend.y, v_uv.y);
        if (fade > 0.0) {
            // 采样半径随渐变带增长，上缘不会出现一条硬边的模糊起止线。
            vec2 radius = vec2(28.0 * fade * g.viewport.x / 393.0) / vec2(textureSize(color, 0));
            vec3 frosted = vec3(0.0);
            float total = 0.0;
            for (int y = -2; y <= 2; ++y) {
                for (int x = -2; x <= 2; ++x) {
                    float weight = exp(-float(x * x + y * y) * .45);
                    frosted +=
                        texture(color, rtUV(clamp(v_uv + vec2(x, y) * radius, vec2(.001), vec2(.999)))).rgb *
                        weight;
                    total += weight;
                }
            }
            frosted = outputColor(aces(frosted / total, mix(.76, .98, theme)));
            // 面板越往下底色越实；上缘保留更多场景颜色，形成渐变过渡层。
            float body = smoothstep(backend.y - transition * .35, backend.y + transition, v_uv.y);
            vec3 tint = mix(vec3(.933, .925, .894), vec3(.075, .110, .094), theme);
            float grain = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - .5;
            vec3 acrylic = mix(frosted, tint, mix(.46, .82, body)) + grain * .002;
            rgb = mix(rgb, acrylic, fade);
        }
    }
    return vec4(rgb, 1);
}
void main() {
    fragColor = effect();
}
