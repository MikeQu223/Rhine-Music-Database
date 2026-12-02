// 透明（玻璃）主题专用着色器公共函数，与原莱茵主题着色器完全隔离。
#include "opticalCommon.glsl"

// 暗场以冷色顶光勾勒倒角，环境光只抬起内托的暗部。
vec3 glassIrradiance(vec3 n, float visibility) {
    float key = max(dot(n, normalize(vec3(-0.33, 0.86, 0.39))), 0.0);
    return vec3(0.020, 0.028, 0.045) * mix(0.48, 1.0, visibility) +
           vec3(0.12, 0.16, 0.24) * key * visibility;
}

vec3 glassSealEmission(vec3 color) {
    // 各色封条使用同一曝光标定，深色封条也有受控的边缘透光。
    return color / (0.24 + max(max(color.r, color.g), color.b));
}

#ifdef RHINE_SURFACE_FRAGMENT
float glassSceneDepth(float depth) {
    return clamp(depth / g.clip.y, 0.0, 1.0);
}

vec3 glassTransmission(sampler2D backdrop, vec3 n, float depth, float width) {
    vec2 uv = gl_FragCoord.xy / g.viewport.xy;
    vec2 viewNormal = (mat3(g.view) * n).xy;
    viewNormal.y *= backend.x > 0.5 ? 1.0 : -1.0;
    vec2 shift = -viewNormal * (0.38 * width / g.viewport.xy);
    vec2 stepUV = vec2(width) / g.viewport.xy;
    vec3 center = texture(backdrop, uv).rgb;
    vec3 sum = center;
    float total = 1.0;
    float depthThreshold = glassSceneDepth(depth - 0.18);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            vec2 offset = vec2(x, y);
            vec4 tap = texture(backdrop, uv + shift + offset * stepUV);
            // 小范围采样遇到前景遮挡时排除该点，避免在玻璃轮廓内复制前排文字。
            float weight = step(depthThreshold, abs(tap.a)) / (1.0 + dot(offset, offset));
            sum += tap.rgb * weight;
            total += weight;
        }
    }
    return sum / total;
}

vec4 glassSurface(Surface material, sampler2D atlas, sampler2D coverTex, sampler2D backdrop,
                  vec2 uv, vec3 normal, vec3 world,
                  float depth, float clarity, vec3 local, float neighborRgb) {
    vec3 eye = normalize(g.eye.xyz - world);
    vec3 n = faceforward(normalize(normal), -eye, normalize(normal));
    float ndv = clamp(dot(n, eye), 0.0, 1.0);
    float grazing = pow(1.0 - ndv, 3.0);
    vec3 reflection = reflect(-eye, n);
    float window = max(dot(reflection, normalize(vec3(-0.48, 0.73, 0.48))), 0.0);
    float fog = smoothstep(g.fog.x, g.fog.y, depth);
    bool shelved = material.darkColor.w > 0.5;
    // 入射光从 +Z 侧跨过实际相邻盒沿；抬起或归位时，投影高度跟随盒体矩阵。
    bool glass = material.flags.x == 15.0;
    float visibility = 1.0;
    if (shelved && !glass) {
        float clearance = world.y - clarity + 0.16;
        visibility = mix(0.32, 1.0, smoothstep(-0.34, 0.10, clearance));
        // 上表面接收天光，挡光主要发生在相邻的竖直盒面。
        visibility = mix(visibility, 1.0, smoothstep(0.42, 0.92, n.y));
    }
    vec3 illumination = glassIrradiance(n, visibility);
    if (shelved && !glass) {
        float ceiling = smoothstep(0.10, 0.92, n.y);
        illumination *= mix(0.55, 0.93, ceiling);
    }
    vec3 emitter = (emitterInverse * vec4(world, 1.0)).xyz;
    // 发光区域覆盖整个折到正面的封条，亮度随离开封条的距离与放入/放出进度衰减。
    vec3 toSeal = vec3(clamp(emitter.x, -2.501, -2.159), clamp(emitter.y, 0.055, 3.704), 0.13) - emitter;
    float focusLight = opticalLight.w / (1.0 + 4.2 * dot(toSeal, toSeal));
    vec3 sealLight = glassSealEmission(linearColor(emissionColor.rgb)) * focusLight;
    illumination += sealLight * 0.58;
    if (shelved && !glass) {
        float rgb = floor(neighborRgb + 0.5);
        vec3 tint = vec3(floor(rgb / 2048.0), mod(floor(rgb / 32.0), 64.0), mod(rgb, 32.0));
        float dx = local.x + 2.498;
        float dy = max(world.y - clarity, 0.0) + max(clarity - 3.59 - world.y, 0.0);
        illumination += glassSealEmission(linearColor(tint / vec3(31, 63, 31))) * opticalLight.x *
                        (0.21 / (1.0 + 5.4 * (dx * dx + dy * dy)));
    }
    float frost = g.viewport.w > 0.5 ? mix(0.90, 0.17, clamp(clarity, 0.0, 1.0)) : 0.44;
    vec3 color;
    float alpha = 1.0;
    if (glass) {
        // 同一个封闭盒体的窄面用负 U 标记，窄面的磨砂与大面共用透射颜色。
        bool rim = uv.x < 0.0;
        // 选中与归位唱片的不透明通道以负深度标记封面像素，玻璃按封面淡入进度让过原始盘印。
        float coverMask = 0.0;
        float sharpCover = saturate(material.optics.w);
        if (!rim && sharpCover > 0.001) {
            if (normalParams.w > 0.5) {
                float coverDepth = texelFetch(backdrop, ivec2(gl_FragCoord.xy), 0).a;
                if (coverDepth < 0.0 && abs(-coverDepth - glassSceneDepth(depth)) < 0.65 / g.clip.y) {
                    coverMask = sharpCover;
                }
            } else if (length(local.xy - vec2(0.19, 1.85)) < 1.72) {
                coverMask = sharpCover;
            }
        }
        if (coverMask >= 0.999) {
            discard;
        }
        float roughness = rim ? 0.90 : mix(0.20, 0.88, frost);
        float fresnel = 0.043 + 0.957 * pow(1.0 - ndv, 5.0);
        float windowReflection = pow(window, mix(18.0, 6.0, roughness)) * (rim ? 0.05 : 0.037);
        float broadLight = rim ? 0.032 + 0.019 * n.y : 0.0;
        vec3 sky = vec3(0.47, 0.58, 0.76);
        vec3 reflected = sky * (fresnel * 0.082 + windowReflection + broadLight);
        reflected += sealLight * (rim ? 0.20 : 0.10);
        float density = rim ? 0.54 : mix(0.13, 0.30, roughness);
        float attenuation = exp(-density / max(ndv, 0.45));
        vec3 tint = rim ? vec3(0.032, 0.042, 0.061) : vec3(0.025, 0.034, 0.056);
        vec3 scatter = tint + sealLight * 0.19;
        color = scatter + reflected;
        alpha = 1.0 - attenuation;
        if (normalParams.w > 0.5) {
            float radius = mix(1.0, 7.5, roughness) * clamp(g.viewport.y / 940.0, 0.62, 1.65);
            vec3 transmitted = glassTransmission(backdrop, n, depth, radius);
            color = mix(scatter, transmitted, attenuation) + reflected;
            alpha = rim ? 0.86 : mix(0.52, 0.93, roughness);
        }
        alpha *= 1.0 - coverMask;
    } else if (material.flags.x == 14.0 || material.flags.x == 16.0) {
        vec2 center = vec2(uv.x, 1.0 - uv.y) - 0.5;
        vec2 discUv = mat2(material.extra.z, -material.extra.w, material.extra.w, material.extra.z) * center + 0.5;
        vec2 ray = (eye - n * ndv).xy;
        vec2 transmittedUv = discUv + ray * (0.004 + 0.008 * smoothstep(0.32, 0.5, length(center)));
        vec3 base = linearColor(texture(atlas, vec2(0.0, 0.5) + clamp(transmittedUv, 0.006, 0.994) * 0.5).rgb);
        float groove = dot(center / max(length(center), 0.001), vec2(0.6, -0.8));
        float sheen = pow(1.0 - abs(groove), 3.0);
        float radius = length(center) * 2.0;
        float perimeter = smoothstep(1.0 - 0.19 * frost, 1.0, radius);
        float hub = 1.0 - smoothstep(0.16, 0.32, radius);
        vec3 silver = base * (0.77 + 0.11 * sheen);
        vec3 discColor = mix(silver, vec3(0.40, 0.46, 0.55), max(perimeter, hub) * frost) * illumination;
        if (material.flags.x == 16.0) {
            // 封面沿原 UV 采样，随放入/放出进度在银盘与封面之间平滑淡入淡出。
            float coverFade = saturate(material.optics.w);
            vec3 printColor = linearColor(texture(coverTex, discUv).rgb) * (0.48 + 0.82 * illumination);
            color = mix(discColor, printColor, coverFade);
        } else {
            color = discColor;
        }
    } else {
        // 架上的低多边形唱片和近景结构件从同一图集取色。
        vec3 base = linearColor(texture(atlas, uv).rgb);
        bool metal = uv.y > 0.75 && uv.x > 0.5;
        color = base * illumination;
        color += vec3(0.16, 0.21, 0.30) *
                 (metal ? 0.36 * pow(window, 18.0) : 0.09 * grazing + 0.08 * pow(window, 6.0));
        if (shelved) {
            // 厚盘的外圆在架上仍低于盒体边缘的反光。
            color *= 0.46;
        }
    }
    return vec4(mix(color, g.fogColor.rgb, fog), alpha);
}

vec4 glassSpineColor(sampler2D atlas, float index, float previous, float progress, vec2 uv,
                     vec3 normal, vec3 world, float viewDepth, float spineGlow) {
    // 旧图块可为空白底条或已有标题的封条。淡入只在过渡期间读取两张图。
    vec3 ink = archiveSpineInk(atlas, progress > 0.0 ? index : previous, uv);
    if (progress > 0.0 && progress < 1.0) {
        vec3 paper = archiveSpineInk(atlas, previous, uv);
        ink = mix(paper, ink, smoothstep(0.0, 1.0, progress));
    }
    // 普通封条保留曲名与色相，聚焦与归位封条按放入/放出进度平滑淡入淡出。
    vec3 n = normalize(normal);
    vec3 eye = normalize(g.eye.xyz - world);
    if (dot(n, eye) < 0.0) {
        n = -n;
    }
    float focus = opticalLight.x * saturate(spineGlow);
    float luminance = dot(ink, vec3(0.2126, 0.7152, 0.0722));
    vec3 pigment = mix(vec3(luminance), ink, 0.46 + 0.54 * focus);
    vec3 shaded = pigment * glassIrradiance(n, 0.63) +
                  glassSealEmission(pigment) * (0.062 + 0.54 * focus);
    vec3 color = mix(shaded, g.fogColor.rgb, smoothstep(g.fog.x, g.fog.y, viewDepth));
    return vec4(color, 1.0);
}
#endif
