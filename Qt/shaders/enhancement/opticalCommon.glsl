// 保留原渲染器的 Three.js r183 公式；MIT 归属见 NOTICE。
const float PI = 3.141592653589793;
struct Globals {
    mat4 view;
    mat4 projection;
    mat4 shadow;
    mat4 inverseProjection;
    mat4 aoProjection;
    mat4 aoInverseProjection;
    vec4 eye;
    vec4 fogColor;
    vec4 fog;
    vec4 viewport;
    vec4 clip;
};
struct Surface {
    vec4 color;
    vec4 physical;
    vec4 optics;
    vec4 attenuation;
    vec4 extra;
    vec4 flags;
    vec4 darkColor;
    vec4 emission;
};
layout(std140, binding = 0) uniform GlobalBlock {
    Globals g;
    mat4 correction;
    vec4 backend;
    mat4 emitterWorld;
    mat4 emitterInverse;
    vec4 opticalLight;
    vec4 emissionColor;
    vec4 normalParams;
#ifdef RHINE_SINGLE_PASS_MOTION
    // 运动矢量随主渲染单趟输出所需的两台相机矩阵；顺序必须与 C++ 侧 Globals 尾部一致。
    mat4 previousViewProjection;
    mat4 currentViewProjection;
#endif
};
vec2 rtUV(vec2 uv) {
    return backend.x > 0.5 ? vec2(uv.x, 1 - uv.y) : uv;
}
#define saturate(x) clamp(x, 0.0, 1.0)
float srgb(float v) {
    return v <= .04045 ? v / 12.92 : pow((v + .055) / 1.055, 2.4);
}
vec3 linearColor(vec3 v) {
    return vec3(srgb(v.x), srgb(v.y), srgb(v.z));
}
// 每个图块只存文字覆盖率。选中位随实例提交，滚动高亮不触发图块重绘。
vec4 archiveHudColor(sampler2D atlas, float state, vec2 uv, float opacity) {
    float row = mod(floor(state + 0.5), 8.0);
    vec2 atlasUv = vec2(uv.x, (row + 1.0 - uv.y) / 8.0);
    float alpha = texture(atlas, atlasUv).a;
    vec3 ink = mix(vec3(.125, .169, .161), vec3(.949, .949, .910), g.viewport.z);
    vec3 accent = mix(vec3(128.0 / 255.0, 86.0 / 255.0, 0.0), vec3(1.0, .81, .42), g.viewport.z);
    return vec4(linearColor(mix(ink, accent, step(7.5, state))), alpha * opacity);
}
vec4 archiveSpineColor(sampler2D atlas, float index, vec2 uv, vec3 normal, vec3 world,
                       float viewDepth, vec3 bakedLight) {
    // Independent atlas cells stay a half texel away from their neighbours.
    float slot = floor(index + 0.5);
    vec2 tile = vec2(mod(slot, 64.0) * 24.0, floor(slot / 64.0) * 256.0);
    vec2 texel = vec2(uv.x, 1.0 - uv.y) * vec2(23.0, 255.0) + 0.5;
    vec3 ink = linearColor(texture(atlas, (tile + texel) / vec2(1536.0, 2048.0)).rgb);
    float angle = max(dot(normalize(normal), normalize(g.eye.xyz - world)), 0.0);
    float rimX = 1.0 - smoothstep(0.075, 0.17, min(uv.x, 1.0 - uv.x));
    float rimY = 1.0 - smoothstep(0.005, 0.017, min(uv.y, 1.0 - uv.y));
    float caseEdge = max(rimX, rimY);
    float reflection = caseEdge * (0.035 + 0.1 * pow(1.0 - angle, 3.0));
    vec3 reflected = ink * (0.73 + bakedLight * 0.55) + vec3(reflection);
    vec3 color = mix(reflected, g.fogColor.xyz, smoothstep(g.fog.x, g.fog.y, viewDepth));
    return vec4(color, mix(1.0, 0.36, caseEdge));
}
vec3 outputColor(vec3 x) {
    return mix(1.055 * pow(max(x, 0.0), vec3(1.0 / 2.4)) - .055, 12.92 * x, lessThanEqual(x, vec3(.0031308)));
}
vec3 aces(vec3 c, float exposure) {
    c *= exposure / .6;
    mat3 acesInput =
        mat3(vec3(.59719, .076, .02840), vec3(.35458, .90834, .13383), vec3(.04823, .01566, .83777));
    mat3 acesOutput = mat3(vec3(1.60475, -.10208, -.00327), vec3(-.53108, 1.10813, -.07276),
                           vec3(-.07367, -.00605, 1.07602));
    c = acesInput * c;
    vec3 a = c * (c + .0245786) - .000090537;
    vec3 b = c * (.983729 * c + .4329510) + .238081;
    return saturate(acesOutput * (a / b));
}
float getFace(vec3 d) {
    vec3 a = abs(d);
    if (a.x > a.z) {
        return a.x > a.y ? (d.x > 0 ? 0 : 3) : (d.y > 0 ? 1 : 4);
    }
    return a.z > a.y ? (d.z > 0 ? 2 : 5) : (d.y > 0 ? 1 : 4);
}
