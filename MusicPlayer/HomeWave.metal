#include <metal_stdlib>
using namespace metal;

struct HomeWaveVertex {
    float4 position [[position]];
    float2 field;
    float2 driftOuter;
    float2 driftMiddle;
    float2 driftInner;
    float2 flashAxis;
    float2 contourAxis;
};

struct HomeWaveUniforms {
    float4 motion; // Time, bass, level, beat.
    float4 base;   // Base tint and dark appearance.
    float4 highlight;
    float4 accent;    // Accent tint and flash angle.
    float4 flash;     // Brightest artwork color and flash envelope.
    float4 shape;     // Low, middle and high layer expansion, then overall scale.
    float4 contour;   // Low, middle and high contour deformation.
};

static float2 waveDrift(float time, float phase) {
    return float2(cos(time + phase), sin(time * 0.82 + phase)) * 0.09;
}

vertex HomeWaveVertex homeWaveVertex(uint id [[vertex_id]],
                                      constant HomeWaveUniforms &state [[buffer(0)]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    float time = state.motion.x;
    return {
        float4(uv * 2.0 - 1.0, 0.0, 1.0),
        (uv * 2.0 - 1.0) * 2.4,
        waveDrift(time, 0.0),
        waveDrift(time * 0.86, 2.2),
        waveDrift(time * 0.72, 4.1),
        float2(cos(state.accent.w), sin(state.accent.w)),
        float2(cos(time * 0.93), sin(time * 0.93))
    };
}

static float hashCell(float3 cell) {
    cell = fract(cell * float3(0.1031, 0.1030, 0.0973));
    cell += dot(cell, cell.yxz + 19.19);
    return fract((cell.x + cell.y) * cell.z);
}

// A single octave is sufficient at the scale of the overlapping soft masks.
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

static float4 waveLayer(float2 local, float radius, float width, float time, float phase,
                        float3 lowerColor, float3 upperColor, float opacity) {
    float noise = valueNoise(float3(local * 1.35 + phase, time * 0.7 + phase));
    float distance = length(local) - radius - noise * 0.21;
    float mask = 1.0 - smoothstep(-width, width, distance);
    float glow = 1.0 - smoothstep(0.0, width * 1.2, abs(distance));
    float axis = phase < 1.0 ? local.x : (phase < 3.0 ? local.x * 0.81 - local.y * 0.58 : local.y);
    float colorMix = smoothstep(-0.60, 0.80, axis + 0.42 * noise);
    float3 color = mix(lowerColor, upperColor, colorMix) + 0.08 * glow;
    return float4(saturate(color), opacity * mask);
}

static float4 composite(float4 underneath, float4 layer) {
    return float4(mix(underneath.rgb, layer.rgb, layer.a),
                  mix(underneath.a, 1.0, layer.a));
}

static float2 complexProduct(float2 a, float2 b) {
    return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

static float3 contourWaves(float2 direction, float2 axis) {
    // Powers of a unit direction give two, three and five lobes without fragment trig.
    float2 local = float2(dot(direction, axis), dot(direction, float2(-axis.y, axis.x)));
    float2 two = complexProduct(local, local);
    float2 three = complexProduct(two, local);
    float2 five = complexProduct(three, two);
    return float3(two.x, three.y, five.x);
}

static float flashMask(float2 p, float2 axis, float strength) {
    float2 local = p - axis * mix(1.67, 1.12, strength);
    float across = dot(local, float2(-axis.y, axis.x));
    float along = dot(local, axis);
    float spread = mix(0.80, 0.44, strength);
    float falloff = (along * along * 0.55 + across * across) / spread;
    return (1.0 - smoothstep(0.0, 1.0, falloff)) * strength * strength;
}

fragment half4 homeWaveFragment(HomeWaveVertex in [[stage_in]],
                                constant HomeWaveUniforms &state [[buffer(0)]]) {
    float2 p = in.field / state.shape.w;
    float distance = length(p);
    if (distance >= 2.38) { return half4(0.0h); }

    float time = state.motion.x;
    float bass = state.motion.y;
    float level = state.motion.z;
    float beat = state.motion.w;
    float dark = state.base.w;
    float3 base = state.base.xyz;
    float3 highlight = state.highlight.xyz;
    float3 accent = state.accent.xyz;

    float sharedNoise = valueNoise(float3(p * 0.87, time * 0.58));
    float expansion = 0.21 * sharedNoise + 0.17 * bass + 0.06 * beat;
    float3 lobes = contourWaves(p / max(distance, 0.001), in.contourAxis);
    float3 weights = state.contour.xyz * float3(0.48, 0.43, 0.33);
    weights *= 1.0 + state.shape.xyz;
    float3 bends = lobes * weights;
    bends -= max(bends, float3(0.0)) * 0.34;
    float contour = clamp(bends.x + bends.y + bends.z, -0.64, 0.40);
    float halo = 1.0 - smoothstep(0.55, 2.04, distance - contour);
    float alpha = halo * mix(0.16, 0.28, dark);
    float4 color = float4(accent * alpha, alpha);

    float3 radii = float3(1.48, 1.24, 1.01) + expansion + state.shape.xyz * 0.70 + contour * 0.76 + bends * 0.24;
    color = composite(color, waveLayer(p - in.driftOuter, radii.x, 0.52, time, 0.0,
                                      base, highlight, mix(0.45, 0.55, dark)));
    color = composite(color, waveLayer(p - in.driftMiddle, radii.y, 0.46, time * 0.86, 2.2,
                                      accent, highlight, 0.50 + 0.13 * level));
    color = composite(color, waveLayer(p - in.driftInner, radii.z, 0.43, time * 0.72, 4.1,
                                      accent, base, 0.44 + 0.11 * beat));

    if (state.flash.w > 0.0) {
        float flash = flashMask(p, in.flashAxis, state.flash.w);
        color = composite(color, float4(state.flash.xyz, flash * mix(0.54, 0.68, dark)));
    }

    // Keep the texture edge transparent as the audio pushes the wave outward.
    float edge = 1.0 - smoothstep(2.06, 2.38, distance);
    return half4(color * edge);
}
