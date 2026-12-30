extension LensEmulationEngine {
    internal static let bridgeMetalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct BridgeConvertUniforms {
        uint width;
        uint height;
        uint channels;
        uint decodeSRGB;
        float4 row0;
        float4 row1;
        float4 row2;
    };

    struct DepthVizUniforms {
        uint width;
        uint height;
        float minInvDepth;
        float maxInvDepth;
    };

    inline float srgbToLinear(float x) {
        float ax = abs(x);
        float lin = (ax <= 0.040449936f) ? (ax / 12.92f) : pow((ax + 0.055f) / 1.055f, 2.4f);
        return copysign(lin, x);
    }

    inline float linearToSRGB(float x) {
        float c = clamp(x, 0.0f, 1.0f);
        if (c <= 0.0031308f) {
            return c * 12.92f;
        }
        return 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
    }

    kernel void uploadRGBBufferToLinearP3(
        device const float *srcRGB [[buffer(0)]],
        constant BridgeConvertUniforms &u [[buffer(1)]],
        texture2d<half, access::write> dstP3 [[texture(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.width || gid.y >= u.height) return;
        uint idx = (gid.y * u.width + gid.x) * u.channels;
        float3 rgb = float3(srcRGB[idx], srcRGB[idx + 1], srcRGB[idx + 2]);
        if (u.decodeSRGB != 0u) {
            rgb = float3(srgbToLinear(rgb.r), srgbToLinear(rgb.g), srgbToLinear(rgb.b));
        }
        float3 p3 = float3(
            dot(u.row0.xyz, rgb),
            dot(u.row1.xyz, rgb),
            dot(u.row2.xyz, rgb)
        );
        dstP3.write(half4(half3(p3), half(1.0)), gid);
    }

    kernel void downloadLinearP3ToRGBBuffer(
        texture2d<half, access::read> srcP3 [[texture(0)]],
        constant BridgeConvertUniforms &u [[buffer(0)]],
        device float *dstRGB [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.width || gid.y >= u.height) return;
        float3 p3 = float3(srcP3.read(gid).rgb);
        uint idx = (gid.y * u.width + gid.x) * 3u;
        dstRGB[idx]     = p3.r;
        dstRGB[idx + 1] = p3.g;
        dstRGB[idx + 2] = p3.b;
    }

    kernel void linearP3ToDisplayRGBA8(
        texture2d<half, access::read> srcP3 [[texture(0)]],
        constant BridgeConvertUniforms &u [[buffer(0)]],
        device uchar4 *dstRGBA [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.width || gid.y >= u.height) return;
        float3 p3 = float3(srcP3.read(gid).rgb);
        float r = linearToSRGB(p3.r);
        float g = linearToSRGB(p3.g);
        float b = linearToSRGB(p3.b);
        uchar4 outPx = uchar4(
            uchar(clamp(r * 255.0f + 0.5f, 0.0f, 255.0f)),
            uchar(clamp(g * 255.0f + 0.5f, 0.0f, 255.0f)),
            uchar(clamp(b * 255.0f + 0.5f, 0.0f, 255.0f)),
            255
        );
        dstRGBA[gid.y * u.width + gid.x] = outPx;
    }

    inline float3 turboColormap(float t) {
        t = clamp(t, 0.0f, 1.0f);
        float3 c0 = float3(0.11408901f, 0.06288341f, 0.22483372f);
        float3 c1 = float3(0.24497229f, 0.45967652f, 0.90328443f);
        float3 c2 = float3(0.16362506f, 0.78519918f, 0.57983118f);
        float3 c3 = float3(0.95547000f, 0.77936000f, 0.22792000f);
        float3 c4 = float3(0.89627000f, 0.25849000f, 0.09775000f);
        if (t < 0.25f) return mix(c0, c1, t / 0.25f);
        if (t < 0.50f) return mix(c1, c2, (t - 0.25f) / 0.25f);
        if (t < 0.75f) return mix(c2, c3, (t - 0.50f) / 0.25f);
        return mix(c3, c4, (t - 0.75f) / 0.25f);
    }

    kernel void depthMetersToOverlayRGBA8(
        texture2d<float, access::read> depthTex [[texture(0)]],
        constant DepthVizUniforms &u [[buffer(0)]],
        device uchar4 *dstRGBA [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.width || gid.y >= u.height) return;
        float d = max(depthTex.read(gid).r, 0.02f);
        float invD = 1.0f / d;
        float denom = max(u.maxInvDepth - u.minInvDepth, 1e-4f);
        float norm = clamp((invD - u.minInvDepth) / denom, 0.0f, 1.0f);
        float3 rgb = turboColormap(norm);
        dstRGBA[gid.y * u.width + gid.x] = uchar4(
            uchar(clamp(rgb.r * 255.0f + 0.5f, 0.0f, 255.0f)),
            uchar(clamp(rgb.g * 255.0f + 0.5f, 0.0f, 255.0f)),
            uchar(clamp(rgb.b * 255.0f + 0.5f, 0.0f, 255.0f)),
            255
        );
    }
    """
}
