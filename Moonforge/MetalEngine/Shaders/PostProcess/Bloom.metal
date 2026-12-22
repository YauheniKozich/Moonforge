#include <metal_stdlib>
#include "../Common/ShaderTypes.h"
using namespace metal;

kernel void bloom_extract(texture2d<float,access::read> scene [[texture(0)]], texture2d<float,access::write> bright [[texture(1)]], constant BloomParameters& params [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= bright.get_width() || pixel.y >= bright.get_height()) return;
    float3 color = 0;
    // Threshold before downsampling so small glowing eyes do not disappear.
    for (uint y=0;y<4;++y) for (uint x=0;x<4;++x) {
        uint2 p = min(pixel*4+uint2(x,y),uint2(scene.get_width()-1,scene.get_height()-1));
        float3 sample = scene.read(p).rgb;
        float peak = max(sample.r,max(sample.g,sample.b));
        float contribution = smoothstep(params.extractAndMix.x, params.extractAndMix.y, peak);
        color += sample * contribution;
    }
    bright.write(float4(color/16.0,1),pixel);
}

kernel void bloom_downsample(
    texture2d<float> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    uint2 pixel [[thread_position_in_grid]]
) {
    if (pixel.x >= destination.get_width() || pixel.y >= destination.get_height()) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = 1.0 / float2(source.get_width(), source.get_height());
    float2 uv = (float2(pixel) + 0.5) / float2(destination.get_width(), destination.get_height());

    // 13-tap energy-preserving downsample filter (Jimenez 2014).
    float3 a = source.sample(linearClamp, uv + float2(-2.0, -2.0) * texel).rgb;
    float3 b = source.sample(linearClamp, uv + float2( 0.0, -2.0) * texel).rgb;
    float3 c = source.sample(linearClamp, uv + float2( 2.0, -2.0) * texel).rgb;
    float3 d = source.sample(linearClamp, uv + float2(-1.0, -1.0) * texel).rgb;
    float3 e = source.sample(linearClamp, uv).rgb;
    float3 f = source.sample(linearClamp, uv + float2( 1.0, -1.0) * texel).rgb;
    float3 g = source.sample(linearClamp, uv + float2(-2.0,  0.0) * texel).rgb;
    float3 h = source.sample(linearClamp, uv + float2( 2.0,  0.0) * texel).rgb;
    float3 i = source.sample(linearClamp, uv + float2(-1.0,  1.0) * texel).rgb;
    float3 j = source.sample(linearClamp, uv + float2( 1.0,  1.0) * texel).rgb;
    float3 k = source.sample(linearClamp, uv + float2(-2.0,  2.0) * texel).rgb;
    float3 l = source.sample(linearClamp, uv + float2( 0.0,  2.0) * texel).rgb;
    float3 m = source.sample(linearClamp, uv + float2( 2.0,  2.0) * texel).rgb;

    float3 result = e * 0.125;
    result += (d + f + i + j) * 0.125;
    result += (b + g + h + l) * 0.0625;
    result += (a + c + k + m) * 0.03125;
    destination.write(float4(max(result, float3(0.0)), 1.0), pixel);
}

kernel void bloom_upsample(
    texture2d<float> lower [[texture(0)]],
    texture2d<float> detail [[texture(1)]],
    texture2d<float, access::write> destination [[texture(2)]],
    constant BloomParameters& params [[buffer(0)]],
    uint2 pixel [[thread_position_in_grid]]
) {
    if (pixel.x >= destination.get_width() || pixel.y >= destination.get_height()) return;
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 texel = 1.0 / float2(lower.get_width(), lower.get_height());
    float2 uv = (float2(pixel) + 0.5) / float2(destination.get_width(), destination.get_height());

    // 3x3 tent filter upsampling combined with the matching pyramid detail level.
    float3 upsampled = lower.sample(linearClamp, uv + float2(-1.0, -1.0) * texel).rgb * 1.0;
    upsampled += lower.sample(linearClamp, uv + float2( 0.0, -1.0) * texel).rgb * 2.0;
    upsampled += lower.sample(linearClamp, uv + float2( 1.0, -1.0) * texel).rgb * 1.0;
    upsampled += lower.sample(linearClamp, uv + float2(-1.0,  0.0) * texel).rgb * 2.0;
    upsampled += lower.sample(linearClamp, uv).rgb * 4.0;
    upsampled += lower.sample(linearClamp, uv + float2( 1.0,  0.0) * texel).rgb * 2.0;
    upsampled += lower.sample(linearClamp, uv + float2(-1.0,  1.0) * texel).rgb * 1.0;
    upsampled += lower.sample(linearClamp, uv + float2( 0.0,  1.0) * texel).rgb * 2.0;
    upsampled += lower.sample(linearClamp, uv + float2( 1.0,  1.0) * texel).rgb * 1.0;
    upsampled *= (1.0 / 16.0);

    float3 currentDetail = detail.read(pixel).rgb;
    float3 combined = currentDetail * params.extractAndMix.z + upsampled * params.extractAndMix.w;
    destination.write(float4(max(combined, float3(0.0)), 1.0), pixel);
}

struct BloomOutput { float4 position [[position]]; float2 uv; };
vertex BloomOutput vertex_bloom_composite(uint id [[vertex_id]]) {
    float2 vertices[3] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
    BloomOutput out;
    out.position = float4(vertices[id],0,1);
    out.uv = vertices[id] * float2(0.5,-0.5) + 0.5;
    return out;
}

inline float interleavedGradientNoise(float2 pixel) {
    float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
    return fract(magic.z * fract(dot(pixel, magic.xy)));
}

inline float3 linearToSRGB(float3 c) {
    float3 low = c * 12.92;
    float3 high = 1.055 * pow(max(c, float3(0.0)), float3(1.0 / 2.4)) - 0.055;
    return select(high, low, c <= 0.0031308);
}

inline float3 srgbToLinear(float3 c) {
    float3 low = c / 12.92;
    float3 high = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
    return select(high, low, c <= 0.04045);
}

fragment float4 fragment_bloom_composite(BloomOutput in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]], constant BloomParameters& params [[buffer(0)]]) {
    constexpr sampler sampling(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 color = scene.sample(sampling,in.uv).rgb;
    float3 glow = bloom.sample(sampling,in.uv).rgb;
    float3 hdr = max(color + glow * params.compositeAndVignette.x, float3(0));
    float2 centeredUV = in.uv * 2.0 - 1.0;
    float vignette = 1.0 - params.compositeAndVignette.y * smoothstep(params.compositeAndVignette.z, params.compositeAndVignette.w, dot(centeredUV, centeredUV));
    hdr *= vignette;
    // Fitted ACES tone mapping preserves contrast; extend highlights up to EDR headroom on HDR displays.
    float3 aces = (hdr * (2.51 * hdr + 0.03)) / (hdr * (2.43 * hdr + 0.59) + 0.14);
    float headroom = params.ditherParams.y;
    if (headroom > 1.01) {
        float luma = dot(hdr, float3(0.2126, 0.7152, 0.0722));
        float excess = max(luma - 0.85, 0.0);
        float edrScale = 1.0 + (headroom - 1.0) * (excess / (excess + 1.5));
        return float4(max(aces * edrScale, float3(0.0)), 1.0);
    }
    float n1 = interleavedGradientNoise(in.position.xy);
    float n2 = interleavedGradientNoise(in.position.xy + float2(5.588238, 5.588238));
    float dither = (n1 + n2 - 1.0) * params.ditherParams.x;
    float3 dithered = srgbToLinear(clamp(linearToSRGB(clamp(aces, 0.0, 1.0)) + dither, 0.0, 1.0));
    return float4(dithered, 1);
}
