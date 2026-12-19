/// Metal source compiled at runtime so SwiftPM builds do not depend on a bundled metallib.
/// Coordinates: display uv has top-left origin; source uv is mapped back through the
/// CGImagePropertyOrientation value (1...8) before sampling, so the overlay follows the
/// same rotation/flip applied by OrientedPhoto.
enum ReviewAssistShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 viewportSize;
        float2 orientedSize;
        float2 sourceSize;
        float peakThreshold;
        uint orientation;
        uint clipEnabled;
        uint peakEnabled;
        float highlightThreshold;
        float shadowThreshold;
        float4 peakColor;
    };

    struct RasterizerData {
        float4 position [[position]];
        float2 uv;
    };

    vertex RasterizerData reviewAssistVertex(uint vertexID [[vertex_id]]) {
        const float2 positions[4] = {
            float2(-1.0,  1.0),
            float2( 1.0,  1.0),
            float2(-1.0, -1.0),
            float2( 1.0, -1.0)
        };
        const float2 uvs[4] = {
            float2(0.0, 0.0),
            float2(1.0, 0.0),
            float2(0.0, 1.0),
            float2(1.0, 1.0)
        };
        RasterizerData out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    static inline float2 sourceUV(float2 uv, uint orientation) {
        switch (orientation) {
            case 1: return uv;                              // up
            case 2: return float2(1.0 - uv.x, uv.y);        // upMirrored
            case 3: return float2(1.0 - uv.x, 1.0 - uv.y);  // down
            case 4: return float2(uv.x, 1.0 - uv.y);        // downMirrored
            case 5: return float2(uv.y, uv.x);              // leftMirrored
            case 6: return float2(uv.y, 1.0 - uv.x);        // right (90° clockwise)
            case 7: return float2(1.0 - uv.y, 1.0 - uv.x);  // rightMirrored
            case 8: return float2(1.0 - uv.y, uv.x);        // left (90° counterclockwise)
            default: return uv;
        }
    }

    static inline float luminance(float4 color) {
        return dot(color.rgb, float3(0.2126, 0.7152, 0.0722));
    }

    static inline float4 exactSample(texture2d<float, access::sample> source,
                                     sampler linearSampler, float2 pixel, float2 size) {
        float2 clamped = clamp(pixel, float2(0.0), max(size - 1.0, float2(0.0)));
        return source.sample(linearSampler, (clamped + 0.5) / size);
    }

    /// Bilinear sample one texel past the tap center averages a 2x2 neighborhood,
    /// lightly smoothing luminance before the 3x3 Sobel pass to suppress high-ISO noise.
    static inline float smoothedLuma(texture2d<float, access::sample> source,
                                     sampler linearSampler, float2 center, float2 size,
                                     int dx, int dy) {
        float2 coord = center + float2(dx, dy) + 1.0;
        float2 uv = coord / size;
        return luminance(source.sample(linearSampler, uv));
    }

    fragment float4 reviewAssistFragment(RasterizerData in [[stage_in]],
                                         constant Uniforms &uniforms [[buffer(0)]],
                                         texture2d<float, access::sample> source [[texture(0)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float viewAspect = uniforms.viewportSize.x / max(uniforms.viewportSize.y, 1.0);
        float imageAspect = uniforms.orientedSize.x / max(uniforms.orientedSize.y, 1.0);
        float2 fitScale = float2(1.0);
        if (viewAspect > imageAspect) {
            fitScale.x = imageAspect / viewAspect;
        } else if (viewAspect < imageAspect) {
            fitScale.y = viewAspect / imageAspect;
        }
        float2 offset = (1.0 - fitScale) * 0.5;
        if (in.uv.x < offset.x || in.uv.y < offset.y ||
            in.uv.x > offset.x + fitScale.x || in.uv.y > offset.y + fitScale.y) {
            return float4(0.0);
        }
        float2 displayUV = (in.uv - offset) / fitScale;
        float2 srcUV = sourceUV(displayUV, uniforms.orientation);
        float2 srcPixel = floor(srcUV * uniforms.sourceSize);

        if (uniforms.clipEnabled != 0) {
            float4 color = exactSample(source, linearSampler, srcPixel, uniforms.sourceSize);
            float peak = max(color.r, max(color.g, color.b));
            if (peak >= uniforms.highlightThreshold) {
                float alpha = 0.68;
                return float4(1.0 * alpha, 0.0, 0.0, alpha);
            }
            if (peak <= uniforms.shadowThreshold) {
                float alpha = 0.68;
                return float4(0.0, 0.0, 1.0 * alpha, alpha);
            }
        }

        if (uniforms.peakEnabled != 0) {
            float tl = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize, -1, -1);
            float tc = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize,  0, -1);
            float tr = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize,  1, -1);
            float ml = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize, -1,  0);
            float mr = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize,  1,  0);
            float bl = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize, -1,  1);
            float bc = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize,  0,  1);
            float br = smoothedLuma(source, linearSampler, srcPixel, uniforms.sourceSize,  1,  1);

            float gx = (tr + 2.0 * mr + br) - (tl + 2.0 * ml + bl);
            float gy = (bl + 2.0 * bc + br) - (tl + 2.0 * tc + tr);
            float magnitude = sqrt(gx * gx + gy * gy) * 0.25;
            if (magnitude >= uniforms.peakThreshold) {
                float alpha = 0.92;
                return float4(uniforms.peakColor.rgb * alpha, alpha);
            }
        }

        return float4(0.0);
    }
    """
}
