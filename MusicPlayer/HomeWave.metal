#include <metal_stdlib>
using namespace metal;

struct HomeWaveVertex {
    float4 position [[position]];
    float2 field;
    float2 driftOuter;
    float2 driftMiddle;
    float2 driftInner;
    float2 contourAxis;
};

struct HomeWaveUniforms {
    float4 motion; // Time, then the brightness of each layer.
    float4 base;   // Base tint and dark appearance.
    float4 highlight;
    float4 accent;
    float4 shape; // Three contour weights, then the radial expansion.
};

static float2 waveDrift(float time, float phase) {
    return float2(cos(time + phase), sin(time * 0.82 + phase)) * 0.10;
}

vertex HomeWaveVertex homeWaveVertex(uint id [[vertex_id]],
                                      constant HomeWaveUniforms &state [[buffer(0)]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    float time = state.motion.x;
    return {
        float4(uv * 2.0 - 1.0, 0.0, 1.0),
        (uv * 2.0 - 1.0) * 2.62,
        waveDrift(time, 0.0),
        waveDrift(time * 0.86, 2.2),
        waveDrift(time * 0.72, 4.1),
        float2(cos(time * 0.93), sin(time * 0.93))
    };
}

static float hashCell(float3 cell) {
    cell = fract(cell * float3(0.1031, 0.1030, 0.0973));
    cell += dot(cell, cell.yxz + 19.19);
    return fract((cell.x + cell.y) * cell.z);
}

static float valueNoise(float3 point) {
    float3 cell = floor(point);
    float3 fraction = fract(point);
    float3 t = fraction * fraction * (3.0 - 2.0 * fraction);
    float lower = mix(
        mix(hashCell(cell), hashCell(cell + float3(1, 0, 0)), t.x),
        mix(hashCell(cell + float3(0, 1, 0)), hashCell(cell + float3(1, 1, 0)), t.x),
        t.y
    );
    float upper = mix(
        mix(hashCell(cell + float3(0, 0, 1)), hashCell(cell + float3(1, 0, 1)), t.x),
        mix(hashCell(cell + float3(0, 1, 1)), hashCell(cell + float3(1, 1, 1)), t.x),
        t.y
    );
    return mix(lower, upper, t.z) * 2.0 - 1.0;
}

static float2 complexProduct(float2 a, float2 b) {
    return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

static float3 contourWaves(float2 direction, float2 axis) {
    float2 local = float2(dot(direction, axis), dot(direction, float2(-axis.y, axis.x)));
    float2 two = complexProduct(local, local);
    float2 three = complexProduct(two, local);
    float2 five = complexProduct(three, two);
    return float3(two.x, three.y, five.x);
}

static float4 waveLayer(float2 local, float radius, float width, float tintPosition,
                        float3 lowerColor, float3 upperColor, float opacity, float brightness) {
    float distance = length(local) - radius;
    float mask = 1.0 - smoothstep(-width, width, distance);
    float glow = 1.0 - smoothstep(0.0, width * 1.25, abs(distance));
    float softEdge = 1.0 - smoothstep(0.0, width * 0.66, abs(distance));
    float light = brightness * mix(glow, softEdge, 0.72);
    float colorMix = smoothstep(-0.60, 0.80, tintPosition);
    float3 color = mix(lowerColor, upperColor, colorMix);
    color = mix(color, saturate(color + 0.32), 0.24 * glow + 0.65 * light);
    return float4(color, opacity * mask + 0.07 * glow + 0.23 * light);
}

static float4 composite(float4 underneath, float4 layer) {
    return float4(mix(underneath.rgb, layer.rgb, layer.a),
                  mix(underneath.a, 1.0, layer.a));
}

fragment half4 homeWaveFragment(HomeWaveVertex in [[stage_in]],
                                constant HomeWaveUniforms &state [[buffer(0)]]) {
    float2 p = in.field;
    float distance = length(p);
    if (distance >= 2.52) { return half4(0.0h); }

    float3 brightness = state.motion.yzw;
    float dark = state.base.w;
    float3 base = state.base.xyz;
    float3 highlight = state.highlight.xyz;
    float3 accent = state.accent.xyz;

    // Share one noise field across the overlapping layers to keep pixel work low.
    float noise = valueNoise(float3(p * 0.98, state.motion.x * 0.58));
    float3 lobes = contourWaves(p / max(distance, 0.001), in.contourAxis);
    float3 bends = lobes * state.shape.xyz * float3(0.48, 0.43, 0.33);
    bends -= max(bends, float3(0.0)) * 0.34;
    float contour = clamp(bends.x + bends.y + bends.z, -0.64, 0.40);
    float halo = 1.0 - smoothstep(0.55, 2.20, distance - contour);
    float alpha = halo * mix(0.16, 0.28, dark);
    float4 color = float4(accent * alpha, alpha);

    float3 radii = float3(1.48, 1.24, 1.01) + 0.29 * noise + state.shape.w + contour * 0.76 + bends * 0.24;
    color = composite(color, waveLayer(p - in.driftOuter, radii.x, 0.52, p.x + 0.30 * noise,
                                      base, highlight, mix(0.45, 0.55, dark), brightness.x));
    color = composite(color, waveLayer(p - in.driftMiddle, radii.y, 0.46, dot(p, float2(0.81, -0.58)) - 0.30 * noise,
                                      accent, highlight, 0.50, brightness.y));
    color = composite(color, waveLayer(p - in.driftInner, radii.z, 0.43, p.y + 0.26 * noise,
                                      accent, base, 0.44, brightness.z));

    float edge = 1.0 - smoothstep(2.12, 2.52, distance);
    return half4(color * edge);
}
