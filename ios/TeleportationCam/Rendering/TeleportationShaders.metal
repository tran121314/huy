#include <metal_stdlib>
using namespace metal;

struct InstantVFXUniforms {
    float2 resolution;
    float2 center;
    float scaleX;
    float scaleY;
    float shiftX;
    float visibility;
    float progress;
    float envelope;
    float flash;
    float glowStrength;
    int phase;            // 0 = VISIBLE, 1 = DISAPPEARING, 2 = HIDDEN, 3 = APPEARING
    int completeHide;     // 1 = strict background only when HIDDEN / dissolve on APPEARING
    int privacyLocked;    // 1 = fail-closed output only (bg or lock frame)
};

kernel void instantTransmissionComposite(
    texture2d<float, access::sample> liveTex [[texture(0)]],
    texture2d<float, access::sample> bgTex   [[texture(1)]],
    texture2d<float, access::sample> maskTex [[texture(2)]],
    texture2d<float, access::write>  outTex  [[texture(3)]],
    constant InstantVFXUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_at_grid]]
) {
    if (gid.x >= uint(u.resolution.x) || gid.y >= uint(u.resolution.y)) {
        return;
    }

    constexpr sampler linearSampler(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 pos = float2(gid) + float2(0.5);

    // Privacy Lock / Complete-Hide HIDDEN: NEVER sample liveTex!
    if (u.privacyLocked == 1 || (u.phase == 2 && u.completeHide == 1)) {
        float4 bg = bgTex.sample(linearSampler, pos);
        outTex.write(float4(bg.rgb, 1.0), gid);
        return;
    }

    if (u.phase == 0) {
        float4 live = liveTex.sample(linearSampler, pos);
        outTex.write(float4(live.rgb, 1.0), gid);
        return;
    }

    float4 bg = bgTex.sample(linearSampler, pos);
    float4 live = liveTex.sample(linearSampler, pos);
    float maskVal = clamp(maskTex.sample(linearSampler, pos).r, 0.0, 1.0);

    if (u.phase == 2) {
        float3 replaced = mix(live.rgb, bg.rgb, maskVal);
        outTex.write(float4(replaced, 1.0), gid);
        return;
    }

    // Cleaned base background
    float3 cleaned = (u.completeHide == 1) ? bg.rgb : mix(live.rgb, bg.rgb, maskVal);
    float3 outputRGB;

    if (u.phase == 3 && u.completeHide == 1) {
        outputRGB = mix(bg.rgb, live.rgb, float(u.visibility));
    } else {
        // Inverse affine warp of premultiplied foreground around mask centroid
        float tx = u.center.x * (1.0 - u.scaleX) + u.shiftX;
        float ty = u.center.y * (1.0 - u.scaleY);
        float2 srcPos = float2((pos.x - tx) / max(u.scaleX, 0.05), (pos.y - ty) / max(u.scaleY, 0.05));

        float4 srcLive = liveTex.sample(linearSampler, srcPos);
        float srcMask = clamp(maskTex.sample(linearSampler, srcPos).r, 0.0, 1.0);
        if (srcPos.x < 0.0 || srcPos.x >= u.resolution.x || srcPos.y < 0.0 || srcPos.y >= u.resolution.y) {
            srcMask = 0.0;
        }
        float alpha = srcMask * u.visibility;
        outputRGB = cleaned * (1.0 - alpha) + (srcLive.rgb * srcMask) * u.visibility;
    }

    // Procedural energy silhouette edge + radial light flash + sinusoidal displacement
    if (u.glowStrength > 0.0) {
        float r = 2.0;
        float mMax = max(
            max(maskTex.sample(linearSampler, pos + float2(r, 0)).r, maskTex.sample(linearSampler, pos - float2(r, 0)).r),
            max(maskTex.sample(linearSampler, pos + float2(0, r)).r, maskTex.sample(linearSampler, pos - float2(0, r)).r)
        );
        float mMin = min(
            min(maskTex.sample(linearSampler, pos + float2(r, 0)).r, maskTex.sample(linearSampler, pos - float2(r, 0)).r),
            min(maskTex.sample(linearSampler, pos + float2(0, r)).r, maskTex.sample(linearSampler, pos - float2(0, r)).r)
        );
        float edge = clamp((mMax - mMin) * 2.0, 0.0, 1.0);

        float2 normDelta = (pos - u.center) / float2(max(u.resolution.x * 0.25, 1.0), max(u.resolution.y * 0.5, 1.0));
        float radial = exp(-dot(normDelta, normDelta) * 2.0);

        // Sinusoidal horizontal warp during peak disappearing flash
        if (u.phase == 1 && u.flash * u.envelope > 0.2) {
            float wave = sin(pos.y * 0.12 + u.progress * 25.0) * 6.0 * radial * u.flash;
            float2 wavePos = clamp(pos + float2(wave, 0.0), float2(0.0), u.resolution - float2(1.0));
            // Re-sample cleaned/warped mix safely if near boundary
            float4 waveBg = bgTex.sample(linearSampler, wavePos);
            outputRGB = mix(outputRGB, waveBg.rgb, 0.35 * radial * u.flash);
        }

        // Gold/amber edge aura + cool blue-white core flash (BGRA -> RGB ordering)
        float3 edgeGlow = float3(0.39, 0.75, 0.94) * edge * 1.4;
        float3 coreFlash = float3(1.0, 0.82, 0.71) * radial * u.flash * 0.75;
        outputRGB += (edgeGlow + coreFlash) * u.envelope * u.glowStrength;
    }

    outTex.write(float4(clamp(outputRGB, 0.0, 1.0), 1.0), gid);
}
