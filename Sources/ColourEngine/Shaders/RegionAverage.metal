#include <metal_stdlib>
using namespace metal;

static float3 toLinear(float3 srgb) {
    return select(srgb / 12.92f, pow((srgb + 0.055f) / 1.055f, float3(2.4f)), srgb > 0.04045f);
}

// One 64-thread group per zone. Sample the centre of each cell in a
// stratified grid, covering small regions pixel-for-pixel.
kernel void averageRegions(
    texture2d<float, access::read> image [[texture(0)]],
    const device uint4 *bounds [[buffer(0)]],
    device float4 *averages [[buffer(1)]],
    uint3 group [[threadgroup_position_in_grid]],
    uint lane [[thread_index_in_threadgroup]]
) {
    const uint4 region = bounds[group.x];
    const uint2 size = region.zw - region.xy;
    const uint2 grid = min(size, uint2(32));
    const uint count = grid.x * grid.y;
    float3 sum = float3(0.0f);
    for (uint index = lane; index < count; index += 64u) {
        const uint2 cell = uint2(index % grid.x, index / grid.x);
        const uint2 offset = ((2u * cell + 1u) * size) / (2u * grid);
        sum += toLinear(image.read(region.xy + offset).rgb);
    }

    threadgroup float4 partial[64];
    partial[lane] = float4(sum, 0.0f);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32; stride > 0; stride /= 2) {
        if (lane < stride) {
            partial[lane] += partial[lane + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (lane == 0) {
        averages[group.x] = partial[0] / float(count);
    }
}

// Finds the brightest point on 180 evenly spaced rows, then on 180 columns.
// LetterboxDetector uses these to find black bars. Keep the count in step with it.
constant uint lineCount = 180;
constant uint pointsPerLine = 128;

kernel void lineBrightness(
    texture2d<float, access::read> image [[texture(0)]],
    device float *lines [[buffer(0)]],
    uint index [[thread_position_in_grid]]
) {
    const uint2 size = uint2(image.get_width(), image.get_height());
    const bool isRow = index < lineCount;
    const uint line = isRow ? index : index - lineCount;
    const uint across = isRow ? size.y : size.x;
    const uint along = isRow ? size.x : size.y;
    const uint position = ((2u * line + 1u) * across) / (2u * lineCount);
    float peak = 0.0f;
    for (uint point = 0; point < pointsPerLine; point++) {
        const uint distance = ((2u * point + 1u) * along) / (2u * pointsPerLine);
        const float3 colour = image.read(isRow ? uint2(distance, position) : uint2(position, distance)).rgb;
        peak = max(peak, max3(colour.r, colour.g, colour.b));
    }
    lines[index] = peak;
}
