#include <metal_stdlib>
using namespace metal;

struct InkVertexIn {
    float x;
    float y;
    float edgeSign;
    float arcLength;
    float halfWidth;
    float force;
    float altitude;
    float azimuth;
};

struct StrokeUniforms {
    float4x4 viewProjMatrix;
    float4 color;
    float zoomScale;
    float toolKind;      // 0=pen, 1=fountain, 2=pencil, 3=calligraphy, 4=highlighter
    float timePhase;
    float grainStrength;
};

struct VertexOut {
    float4 position [[position]];
    float2 worldPos;
    float edgeSign;
    float arcLength;
    float halfWidth;
    float force;
    float altitude;
};

// High-frequency deterministic noise for procedural graphite grain (no external texture needed)
static inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0f - 2.0f * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0f, 0.0f));
    float c = hash21(i + float2(0.0f, 1.0f));
    float d = hash21(i + float2(1.0f, 1.0f));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

vertex VertexOut inkVertexShader(
    uint vertexID [[vertex_id]],
    const device InkVertexIn* vertices [[buffer(0)]],
    constant StrokeUniforms& uniforms [[buffer(1)]]
) {
    InkVertexIn v = vertices[vertexID];
    float4 world = float4(v.x, v.y, 0.0f, 1.0f);
    VertexOut out;
    out.position = uniforms.viewProjMatrix * world;
    out.worldPos = float2(v.x, v.y);
    out.edgeSign = v.edgeSign;
    out.arcLength = v.arcLength;
    out.halfWidth = v.halfWidth;
    out.force = v.force;
    out.altitude = v.altitude;
    return out;
}

fragment float4 inkFragmentShader(
    VertexOut in [[stage_in]],
    constant StrokeUniforms& uniforms [[buffer(1)]]
) {
    // Crisp analytical sub-pixel AA across the ribbon edge at any zoom (10% to 1000%)
    float edgeDist = abs(in.edgeSign);
    float feather = max(fwidth(edgeDist), 0.02f);
    float coverage = 1.0f - smoothstep(1.0f - feather, 1.0f + feather * 0.35f, edgeDist);

    float alpha = uniforms.color.a * coverage;

    if (uniforms.toolKind > 1.5f && uniforms.toolKind < 2.5f) {
        // Fine-grained Notability-style HB graphite core + organic paper tooth along outer edge
        float gFine = valueNoise(in.worldPos * 6.5f);
        float gMicro = valueNoise(in.worldPos * 16.0f + float2(11.3f, 7.1f));
        float gFiber = valueNoise(float2(in.worldPos.x * 3.2f, in.worldPos.y * 9.8f));
        float paperTooth = gFine * 0.45f + gMicro * 0.35f + gFiber * 0.20f;

        float tiltFactor = clamp((1.08f - in.altitude) / (0.28f * 3.1415926f), 0.0f, 1.0f);
        float forceDensity = clamp(in.force * 0.55f + 0.45f, 0.30f, 1.0f);

        float radialBreakup = smoothstep(0.35f, 1.0f, edgeDist);
        float low = mix(0.18f, 0.42f, radialBreakup) + tiltFactor * 0.14f - (forceDensity - 0.5f) * 0.14f;
        float grainMask = smoothstep(low - 0.16f, low + 0.24f, paperTooth);
        float coreRichness = mix(0.84f, 1.0f, grainMask);
        float edgeFeather = 1.0f - smoothstep(0.60f, 1.0f, edgeDist) * mix(0.45f, 0.78f, 1.0f - grainMask);
        float graphiteBaseOpacity = mix(0.86f, 0.58f, tiltFactor);
        alpha *= mix(coreRichness, grainMask, radialBreakup) * edgeFeather * graphiteBaseOpacity;
    }

    return float4(uniforms.color.rgb * alpha, alpha);
}

// Full-screen textured quad helper for compositing highlighter & committed cache layers
struct QuadVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex QuadVertexOut fullscreenQuadVertex(uint vertexID [[vertex_id]]) {
    const float2 positions[4] = {
        float2(-1.0f, -1.0f),
        float2( 1.0f, -1.0f),
        float2(-1.0f,  1.0f),
        float2( 1.0f,  1.0f)
    };
    const float2 uvs[4] = {
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f),
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f)
    };
    QuadVertexOut out;
    out.position = float4(positions[vertexID], 0.0f, 1.0f);
    out.uv = uvs[vertexID];
    return out;
}

fragment float4 compositeLayerFragment(
    QuadVertexOut in [[stage_in]],
    texture2d<float> layerTexture [[texture(0)]],
    constant float& opacity [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 texel = layerTexture.sample(s, in.uv);
    return texel * opacity;
}
