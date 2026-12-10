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
    float dashMode;      // 0=solid, 1=dashed, 2=dotted
    float dashWidth;     // base stroke width in canvas points
    float screenScale;   // display contentScaleFactor (e.g. 2.0 on Retina iPad)
    float pad1;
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
    // 1-pixel physical screen outer feather AA across ribbon, caps, corners, and dash/dot SDF shapes
    float pxScale = max(uniforms.zoomScale * max(uniforms.screenScale, 1.0f), 0.25f);
    float pixelHalfWidth = max(in.halfWidth * pxScale, 0.55f);
    float featherCanvas = 1.0f / pxScale;
    float edgeDist = abs(in.edgeSign);
    float signedOutPx = (edgeDist - 1.0f) * pixelHalfWidth;
    float coverage = 1.0f - smoothstep(0.0f, 1.0f, signedOutPx);

    if (uniforms.dashMode > 0.5f) {
        float r = max(in.halfWidth, 0.45f);
        if (uniforms.dashMode < 1.5f) {
            // Dashed rounded-capsule SDF segments along arcLength
            float period = max(uniforms.dashWidth * 4.8f, 10.0f);
            float dashLen = max(uniforms.dashWidth * 2.6f, 5.2f);
            float halfBody = max((dashLen - 2.0f * r) * 0.5f, 0.0f);
            float shiftArc = in.arcLength + period * 0.5f;
            float phase = shiftArc - period * floor(shiftArc / period);
            float dx = max(abs(phase - period * 0.5f) - halfBody, 0.0f);
            float dy = edgeDist * r;
            float dist = length(float2(dx, dy));
            coverage = 1.0f - smoothstep(r, r + featherCanvas, dist);
        } else {
            // Dotted perfect anti-aliased circles at ANY zoom
            float period = max(uniforms.dashWidth * 2.6f, 5.5f);
            float shiftArc = in.arcLength + period * 0.5f;
            float phase = shiftArc - period * floor(shiftArc / period);
            float dx = abs(phase - period * 0.5f);
            float dy = edgeDist * r;
            float dist = length(float2(dx, dy));
            coverage = 1.0f - smoothstep(r, r + featherCanvas, dist);
        }
    }

    float alpha = uniforms.color.a * coverage;

    if (uniforms.toolKind > 1.5f && uniforms.toolKind < 2.5f) {
        // Fine realistic graphite grain: crisp concentrated tip upright -> soft feathery charcoal shading tilted
        float2 wp = in.worldPos;
        float2 wpR1 = float2(wp.x * 0.866025f - wp.y * 0.5f, wp.x * 0.5f + wp.y * 0.866025f);
        float2 wpR2 = float2(wp.x * 0.642788f + wp.y * 0.766044f, -wp.x * 0.766044f + wp.y * 0.642788f);
        float gMacro = valueNoise(wp * 0.95f);
        float gTooth = valueNoise(wpR1 * 2.15f + float2(5.1f, 9.7f));
        float gMicro = valueNoise(wpR2 * 4.10f + float2(14.3f, 22.9f));
        float speckA = hash21(floor(wp * 2.60f + float2(3.1f, 7.3f)));
        float speckB = hash21(floor(wpR1 * 3.80f + float2(19.7f, 11.4f)));
        float speckle = speckA * 0.55f + speckB * 0.45f;
        float rawGrain = gTooth * 0.36f + gMicro * 0.32f + speckle * 0.22f + gMacro * 0.10f;
        float paperGrain = clamp((rawGrain - 0.20f) / 0.56f, 0.0f, 1.0f);

        float tiltFactor = clamp((0.92f - in.altitude) / 0.68f, 0.0f, 1.0f);
        float forceDensity = clamp(in.force * 0.68f + 0.32f, 0.22f, 1.0f);

        // Upright: crisp textured core fading smoothly to dusty edges
        float uprightEdge = smoothstep(0.42f, 0.98f, edgeDist);
        float uprightCore = mix(0.52f, 1.0f, paperGrain);
        float uprightRim = smoothstep(mix(0.22f, 0.72f, uprightEdge) - 0.10f, mix(0.22f, 0.72f, uprightEdge) + 0.10f, paperGrain);
        float uprightAlpha = mix(uprightCore, uprightRim * 0.92f, uprightEdge) * 0.88f * mix(0.66f, 1.0f, forceDensity);

        // Tilted: broad velvety charcoal shading across fine paper tooth with soft feathered borders
        float shadedEdge = pow(max(0.0f, 1.0f - edgeDist), 0.72f);
        float shadedTooth = smoothstep(0.16f, 0.86f, paperGrain * 0.82f + speckA * 0.18f);
        float shadedAlpha = shadedEdge * mix(0.24f, 0.95f, shadedTooth) * 0.56f * mix(0.52f, 1.0f, forceDensity);

        alpha *= mix(uprightAlpha, shadedAlpha, tiltFactor);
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
