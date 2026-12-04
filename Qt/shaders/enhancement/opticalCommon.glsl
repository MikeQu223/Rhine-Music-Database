// 保留原渲染器的 Three.js r183 公式；MIT 归属见 NOTICE。
const float PI = 3.141592653589793;

// 先在预乘空间混合，再交给使用直通 alpha 的材质管线。
vec4 blendOpticalAppearance(vec4 rack, vec4 detail, float weight) {
    float alpha = mix(rack.a, detail.a, weight);
    vec3 premultiplied = mix(rack.rgb * rack.a, detail.rgb * detail.a, weight);
    return vec4(premultiplied / max(alpha, 0.00001), alpha);
}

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
// 每个图块只存文字覆盖率。选中位与边缘淡出权重随实例提交，滚动高亮和淡出不触发图块重绘。
#ifdef RHINE_SURFACE_FRAGMENT
vec4 archiveHudColor(sampler2D atlas, float state, float fade, vec2 uv, float opacity) {
    float row = mod(floor(state + 0.5), 8.0);
    vec2 atlasSize = vec2(textureSize(atlas, 0));
    vec2 tileSize = atlasSize / vec2(1.0, 8.0);
    vec2 pixel = vec2(uv.x, 1.0 - uv.y) * tileSize;
    float footprint = max(length(dFdx(pixel)), length(dFdy(pixel)));
    // 各行独立上传到第 6 层，每行最少 3 个纹素。
    float lod = clamp(log2(max(1.0, footprint)), 0.0, 6.0);
    float inset = 0.5 * exp2(ceil(lod));
    pixel = clamp(pixel, vec2(inset), tileSize - inset);
    vec2 atlasUv = (pixel + vec2(0.0, row * tileSize.y)) / atlasSize;
    float alpha = textureLod(atlas, atlasUv, lod).r;
    vec3 ink = mix(vec3(.125, .169, .161), vec3(.949, .949, .910), g.viewport.z);
    vec3 accent = mix(vec3(128.0 / 255.0, 86.0 / 255.0, 0.0), vec3(1.0, .81, .42), g.viewport.z);
    return vec4(linearColor(mix(ink, accent, step(7.5, state))), alpha * opacity * clamp(fade, 0.0, 1.0));
}
#endif
// 三维全息索引标尺：解析绘制笔直粗轨道线、刻度、固定琥珀定位框与引导条，并从静态 0-9 数字图集采样三位编号。
// code < -2.5 为固定于焦点槽位的黄色定位指示器（菱形准星、直角定位框、向右引导条）；
// -2.5 <= code < -1.5 为贯穿并延伸至视口外的笔直粗轨道段；
// code >= 0.5 为随歌单行滑动的三位编号与主刻度，未选中/选中色与淡出权重和 3D 歌单文字完全一致。
vec4 archiveIndexColor(sampler2D digits, float code, float fade, float themeOrSpan,
                       vec2 uv, vec2 uvFw, vec2 digitDx, vec2 digitDy, float opacity) {
    uvFw = max(uvFw, vec2(1e-5));

    // 与 archiveHudColor 保持完全一致的明暗主题墨色与琥珀强调色（#805600 / #FFCF6B）。
    vec3 ink = mix(vec3(.125, .169, .161), vec3(.949, .949, .910), g.viewport.z);
    vec3 accent = mix(vec3(128.0 / 255.0, 86.0 / 255.0, 0.0), vec3(1.0, .81, .42), g.viewport.z);

    if (code < -2.5) {
        // 固定于中心焦点槽位的黄色粗线定位指示器，让编号随歌单行平滑滑入框内。
        float hx = max(0.022, 1.30 * uvFw.x);
        float hy = max(0.034, 1.30 * uvFw.y);
        vec2 rDelta = vec2((uv.x - 0.14) / 0.056, (uv.y - 0.5) / 0.098);
        float diamond = abs(rDelta.x) + abs(rDelta.y);
        float diamondFw = max(uvFw.x / 0.056 + uvFw.y / 0.098, 1e-4);
        float reticleRing = 1.0 - smoothstep(0.26, 0.26 + diamondFw * 1.2, abs(diamond - 1.0));
        float reticleCore = 1.0 - smoothstep(0.44, 0.44 + diamondFw * 1.2, diamond);

        float inBoxX = step(0.22, uv.x) * step(uv.x, 0.84);
        float inBoxY = step(0.14, uv.y) * step(uv.y, 0.86);
        float cornerX = (step(0.22, uv.x) * step(uv.x, 0.33)) + (step(0.73, uv.x) * step(uv.x, 0.84));
        float cornerY = (step(0.14, uv.y) * step(uv.y, 0.32)) + (step(0.68, uv.y) * step(uv.y, 0.86));
        float frameH = (1.0 - smoothstep(hy * 0.50, hy * 1.35, min(abs(uv.y - 0.14), abs(uv.y - 0.86)))) *
                       min(cornerX, 1.0) * inBoxX;
        float frameV = (1.0 - smoothstep(hx * 0.50, hx * 1.35, min(abs(uv.x - 0.22), abs(uv.x - 0.84)))) *
                       min(cornerY, 1.0) * inBoxY;
        float bracket = max(frameH, frameV);

        float leaderLine = (1.0 - smoothstep(hy * 0.50, hy * 1.35, abs(uv.y - 0.5))) *
                           step(0.84, uv.x) * step(uv.x, 0.98);
        float leaderCap = step(0.955, uv.x) * step(uv.x, 0.998) * step(0.41, uv.y) * step(uv.y, 0.59);

        float cov = max(max(reticleRing, reticleCore), max(bracket, max(leaderLine, leaderCap)));
        return vec4(linearColor(accent), cov * opacity);
    }

    if (code < -1.5) {
        // 始终笔直延伸至视口外的粗结构轨道线与段内副刻度（位于 u = 0.5，沿 v = 0..1 均分相邻歌单行）。
        float lineHalf = max(0.068, 1.35 * uvFw.x);
        float spine = 1.0 - smoothstep(lineHalf * 0.50, lineHalf * 1.35, abs(uv.x - 0.5));
        float subV = fract(uv.y * 4.0 + 0.5) - 0.5;
        float tickHalf = max(0.022, 1.05 * uvFw.y);
        float subTickMask = step(0.10, uv.y) * step(uv.y, 0.90) * step(0.16, uv.x) * step(uv.x, 0.50);
        float subTick = (1.0 - smoothstep(tickHalf * 0.50, tickHalf * 1.35, abs(subV / 4.0))) * subTickMask * 0.85;
        float cov = max(spine * 0.92, subTick * 0.82);
        return vec4(linearColor(ink), cov * opacity);
    }

    if (code < 0.5) {
        return vec4(0.0);
    }

    float sel = clamp(themeOrSpan, 0.0, 1.0);

    // 随行滑动的主刻度（u = 0.02..0.24, v = 0.5）与三位等宽编号，按与 3D 歌单文字相同的不透明度与配色渲染。
    float hy = max(0.032, 1.25 * uvFw.y);
    float majorTick = (1.0 - smoothstep(hy * 0.50, hy * 1.35, abs(uv.y - 0.5))) *
                      step(0.02, uv.x) * step(uv.x, 0.24);

    float inDigitBox = step(0.26, uv.x) * step(uv.x, 0.80) * step(0.24, uv.y) * step(uv.y, 0.76);
    float slotCoord = clamp((uv.x - 0.26) / 0.18, 0.0, 2.9999);
    float slot = floor(slotCoord);
    float localU = fract(slotCoord);
    float localV = clamp(1.0 - (uv.y - 0.24) / 0.52, 0.0, 1.0);
    float num = clamp(floor(code + 0.5), 0.0, 999.0);
    float d0 = floor(num / 100.0);
    float d1 = mod(floor(num / 10.0), 10.0);
    float d2 = mod(num, 10.0);
    float digit = slot < 0.5 ? d0 : (slot < 1.5 ? d1 : d2);
    vec2 atlasUv = vec2((digit + (localU * 95.0 + 0.5) / 96.0) / 10.0, (localV * 127.0 + 0.5) / 128.0);
    float digitAlpha = textureGrad(digits, atlasUv, digitDx, digitDy).a * inDigitBox;

    float alpha = max(majorTick * 0.92, digitAlpha);
    return vec4(linearColor(mix(ink, accent, sel)), alpha * opacity * clamp(fade, 0.0, 1.0));
}
vec3 archiveSpineInk(sampler2D atlas, float index, vec2 uv) {
    // 保持半像素边界，防止相邻图块串色。
    float slot = floor(index + 0.5);
    vec2 tile = vec2(mod(slot, 64.0) * 24.0, floor(slot / 64.0) * 256.0);
    vec2 texel = vec2(uv.x, 1.0 - uv.y) * vec2(23.0, 255.0) + 0.5;
    return linearColor(texture(atlas, (tile + texel) / vec2(1536.0, 2048.0)).rgb);
}
vec4 archiveSpineColor(sampler2D atlas, float index, float previous, float progress, vec2 uv,
                       vec3 normal, vec3 world, float viewDepth, vec3 bakedLight) {
    // 旧图块可为空白底条或已有标题的封条。淡入只在过渡期间读取两张图。
    vec3 ink = archiveSpineInk(atlas, progress > 0.0 ? index : previous, uv);
    if (progress > 0.0 && progress < 1.0) {
        vec3 paper = archiveSpineInk(atlas, previous, uv);
        ink = mix(paper, ink, smoothstep(0.0, 1.0, progress));
    }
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
