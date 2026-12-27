#include <SwiftUI/SwiftUI_Metal.h>
#include <metal_stdlib>
using namespace metal;

/// Distance from the rim of a rounded rectangle, positive inside, and its outward normal.
/// The normal is smooth for distances below `radius`.
struct Rim {
    float inside;
    float2 normal;
};

static Rim rim(float2 p, float2 half_size, float radius)
{
    float2 q = abs(p) - half_size + radius;
    float2 corner = max(q, 0.0);
    float reach = length(corner);
    float2 normal = reach > 0.0001 ? corner / reach * sign(p) : float2(0.0);
    return { radius - reach - min(max(q.x, q.y), 0.0), normal };
}

/// Bends a bubble's content along its rim the way thick glass does. The middle is
/// untouched. Near the edge, samples come from further inside, so text crossing the
/// rim stretches toward it. Red and blue bend by slightly different amounts.
///
/// `band` must stay below `radius`, where the distance field has a smooth normal.
[[ stitchable ]] half4 bubbleLens(
    float2 position, SwiftUI::Layer layer, float4 bounds, float radius, float band, float strength)
{
    float2 half_size = bounds.zw * 0.5;
    Rim edge = rim(position - bounds.xy - half_size, half_size, radius);
    if (edge.inside >= band) { return layer.sample(position); }

    float t = saturate(1.0 - edge.inside / band);
    float2 bend = edge.normal * (strength * band * t * t);
    half4 color = layer.sample(position - bend);
    color.r = layer.sample(position - bend * 0.985).r;
    color.b = layer.sample(position - bend * 1.015).b;
    return color;
}

static float hash(float3 p)
{
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

static float noise(float3 p)
{
    float3 i = floor(p);
    float3 f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    float4 low = float4(
        hash(i), hash(i + float3(1, 0, 0)), hash(i + float3(0, 1, 0)), hash(i + float3(1, 1, 0)));
    float4 high = float4(
        hash(i + float3(0, 0, 1)), hash(i + float3(1, 0, 1)), hash(i + float3(0, 1, 1)), hash(i + float3(1, 1, 1)));
    float4 z = mix(low, high, f.z);
    float2 y = mix(z.xy, z.zw, f.y);
    return mix(y.x, y.y, f.x);
}

/// Light caught in the rim of the glass: a few soft white patches at uneven spacing that
/// drift and change shape slowly. Each color channel reads the pattern a little further
/// along the rim, which leaves a cool fringe on one side and a warm one on the other.
[[ stitchable ]] half4 rimGlints(
    float2 position, half4 color, float4 bounds, float radius, float time, float dark)
{
    float2 half_size = bounds.zw * 0.5;
    float2 p = position - bounds.xy - half_size;
    Rim edge = rim(p, half_size, radius);
    if (edge.inside < 0.0 || edge.inside > 40.0) { return half4(0.0); }

    float2 point = p + edge.normal * edge.inside;
    float2 along = float2(-edge.normal.y, edge.normal.x);
    float3 light;
    for (int i = 0; i < 3; i++) {
        float2 shifted = point + along * (float(i) - 1.0) * 4.5;
        float value = noise(float3(shifted / 58.0 + float2(time * 0.09, -time * 0.06), time * 0.14));
        float patch = smoothstep(0.52, 0.95, value);
        // Brighter patches reach further into the glass.
        light[i] = patch * exp(-edge.inside / (2.0 + 9.0 * patch));
    }
    light = mix(light, float3((light.r + light.g + light.b) / 3.0), 0.3);
    light *= smoothstep(40.0, 16.0, edge.inside);
    if (dark > 0.5) {
        light *= 0.42;
        return half4(half3(light), half(max(light.r, max(light.g, light.b))));
    }
    // White light doesn’t show on a light page, so draw the shade it would cast.
    light *= 0.2;
    float shade = max(light.r, max(light.g, light.b));
    return half4(half3(shade - light.bgr), half(shade));
}
