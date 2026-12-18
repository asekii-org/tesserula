// src/app/render/shaders/common.slang
// What the passes share: the drawing area, binding points and premultiplication.
module common;

// The drawing area, std140 at uniform block binding 3 (`Shaders::View`).
public struct View
{
    public float2 viewport; // Size in pixels.
    public int2 border;     // Grid offset in the frame, in pixels.
    public float2 origin;   // Bottom left corner in GL window coordinates.
};

[[vk::binding(3)]] public ConstantBuffer<View> view;

// Pixel position p from the top left in clip space.
public float4 ndc(float2 p)
{
    return float4(p.x / view.viewport.x * 2.0 - 1.0, 1.0 - p.y / view.viewport.y * 2.0, 0.0, 1.0);
}

public float4 premultiplied(float4 c)
{
    return float4(c.rgb * c.a, c.a);
}
