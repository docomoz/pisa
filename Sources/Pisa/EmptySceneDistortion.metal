#include <metal_stdlib>
using namespace metal;

static inline float pisaEllMask(float2 uv, float4 zone) {
    if (zone.z <= 0.0001f || zone.w <= 0.0001f) {
        return 0.0f;
    }
    float2 d = (uv - zone.xy) / zone.zw;
    return 1.0f - smoothstep(0.14f, 1.0f, dot(d, d));
}

// pin.x: 0 = none, 1 = aboveY (pin at pin.y, ramp to pin.z), 2 = belowY,
//        3 = leftX, 4 = rightX.
static inline float pisaPinWeight(float2 uv, float3 pin) {
    if (pin.x < 0.5f) {
        return 1.0f;
    }
    float position = pin.x < 2.5f ? uv.y : uv.x;
    return pin.y <= pin.z
        ? smoothstep(pin.y, pin.z, position)
        : 1.0f - smoothstep(pin.z, pin.y, position);
}

static inline float2 pisaZoneOffset(float2 uv, float time, float4 zone, float4 anim, float3 pin) {
    float m = pisaEllMask(uv, zone) * pisaPinWeight(uv, pin);
    if (m <= 0.0001f) {
        return float2(0.0f);
    }
    float waveX = sin(time * anim.z + anim.w + uv.y * 4.5f);
    float waveY = cos(time * anim.z + anim.w + uv.x * 3.5f);
    return float2(waveX * anim.x, waveY * anim.y) * m;
}

/// Calm localized UV distortion for up to 3 isolated regions on an empty-state illustration.
/// Rigid frames, windows, tables, and architecture stay 100% static outside masked regions.
[[ stitchable ]] float2 pisaGentleSway(
    float2 position,
    float2 size,
    float time,
    float4 z0, float4 a0, float3 p0,
    float4 z1, float4 a1, float3 p1,
    float4 z2, float4 a2, float3 p2
) {
    if (size.x <= 1.0f || size.y <= 1.0f) {
        return position;
    }
    float2 uv = position / size;
    float2 delta = float2(0.0f);
    delta += pisaZoneOffset(uv, time, z0, a0, p0);
    delta += pisaZoneOffset(uv, time, z1, a1, p1);
    delta += pisaZoneOffset(uv, time, z2, a2, p2);
    return (uv + delta) * size;
}
