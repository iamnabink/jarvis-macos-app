#include <metal_stdlib>
using namespace metal;

// One particle's fixed identity. Motion is derived in the vertex shader from
// these plus time and audio, so there is no compute pass and nothing to buffer.
struct Particle {
    packed_float3 base;   // unit-sphere direction
    float phase;          // per-particle offset, decorrelates the motion
    float radius;         // 0...1, how far out in the shell it sits
    float band;           // which spectrum band this particle listens to
};

struct Uniforms {
    float4x4 viewProjection;
    float time;
    float amplitude;      // overall loudness, 0...1
    float state;          // 0 idle, 1 listening, 2 thinking, 3 speaking
    float pointScale;     // scales with backing-store size
};

struct VertexOut {
    float4 position [[position]];
    float  pointSize [[point_size]];
    half4  color;
};

// Cheap value noise — enough to keep the shell from looking like a rigid lattice.
static inline float hash(float n) {
    return fract(sin(n) * 43758.5453);
}

static inline float noise(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n = i.x + i.y * 57.0 + i.z * 113.0;
    return mix(mix(mix(hash(n +   0.0), hash(n +   1.0), f.x),
                   mix(hash(n +  57.0), hash(n +  58.0), f.x), f.y),
               mix(mix(hash(n + 113.0), hash(n + 114.0), f.x),
                   mix(hash(n + 170.0), hash(n + 171.0), f.x), f.y), f.z);
}

vertex VertexOut orb_vertex(uint vid                              [[vertex_id]],
                            const device Particle*    particles   [[buffer(0)]],
                            constant Uniforms&        u           [[buffer(1)]],
                            const device float*       bands       [[buffer(2)]])
{
    Particle p = particles[vid];
    float3 dir = normalize(float3(p.base));

    // Each state moves at its own tempo: idle drifts, thinking churns.
    float tempo = (u.state < 0.5) ? 0.10 :   // idle
                  (u.state < 1.5) ? 0.22 :   // listening
                  (u.state < 2.5) ? 0.65 :   // thinking
                                    0.34;    // speaking
    float t = u.time * tempo;

    // Slow rotation about Y so the shell always has some life in it.
    float spin = u.time * 0.08;
    float cs = cos(spin), sn = sin(spin);
    dir = float3(dir.x * cs - dir.z * sn, dir.y, dir.x * sn + dir.z * cs);

    // Audio displacement: each particle tracks one band, so the shell ripples
    // with the actual spectrum rather than pulsing uniformly.
    int bandIndex = clamp(int(p.band), 0, 31);
    float energy = bands[bandIndex];

    // Turbulence keeps the surface alive even in silence.
    float wobble = noise(dir * 2.6 + float3(t, t * 0.7, p.phase)) - 0.5;

    float base = 22.0 + p.radius * 7.0;
    float reach = base
                + wobble * (3.4 + u.amplitude * 9.0)
                + energy * 15.0
                + u.amplitude * 4.0;

    // Thinking pulls the shell inward and tightens it — a visibly different mood.
    if (u.state > 1.5 && u.state < 2.5) {
        reach *= 0.86 + 0.10 * sin(u.time * 2.2 + p.phase * 6.28);
    }

    float3 world = dir * reach;

    VertexOut out;
    out.position = u.viewProjection * float4(world, 1.0);

    // Perspective-correct sizing, with a floor so distant points stay visible.
    float w = max(out.position.w, 0.001);
    out.pointSize = max(1.5, (u.pointScale * (1.0 + energy * 2.2)) / w);

    // JARVIS blue, warming toward white with energy.
    float heat = clamp(energy * 1.7 + u.amplitude * 0.5, 0.0, 1.0);
    half3 cool = half3(0.298h, 0.659h, 0.910h);   // #4ca8e8
    half3 hot  = half3(0.741h, 0.906h, 1.0h);
    half3 rgb  = mix(cool, hot, half(heat));

    float alpha = 0.34 + energy * 0.55 + u.amplitude * 0.16;
    out.color = half4(rgb, half(clamp(alpha, 0.0, 1.0)));
    return out;
}

fragment half4 orb_fragment(VertexOut in            [[stage_in]],
                            float2    pointCoord    [[point_coord]])
{
    // Soft round sprite; additive blending turns the overlap into the glow.
    float d = length(pointCoord - float2(0.5));
    if (d > 0.5) { discard_fragment(); }
    float falloff = 1.0 - smoothstep(0.0, 0.5, d);
    falloff *= falloff;
    return half4(in.color.rgb * in.color.a * half(falloff), in.color.a * half(falloff));
}
