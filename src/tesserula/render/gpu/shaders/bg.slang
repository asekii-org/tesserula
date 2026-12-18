// src/app/render/shaders/bg.slang
// Cell backgrounds from the scene's packed RGBA grid.
import common;

// `Shaders::Bg`, std140 at binding 4.
struct Params
{
    int2 cell;     // Cell size in pixels.
    int2 grid;     // Columns and rows.
    int extend;    // Nonzero: edge cells extend into the border.
    int count;     // Smooth scroll regions drawn shifted.
    int4 rect[4];  // Each region's pixels: left, top, right, bottom (exclusive).
    int4 shift[4]; // Each region's shift in pixels (xy).
    int4 edge[4];  // Each region's edge rows: their shift xy, first and last row (none when first > last).
};

[[vk::binding(4)]] ConstantBuffer<Params> params;
[[vk::binding(5)]] StructuredBuffer<uint> cells;

// The cell of a shifted region drawn at grid pixel *px*: in *c*, or none
// when *blank*. False when *px* lies outside every region.
bool region_cell(int2 px, out int2 c, out bool blank)
{
    blank = false;
    c = int2(0, 0);
    for (int i = 0; i < params.count; i++)
    {
        int4 r = params.rect[i];
        if (px.x < r.x || px.y < r.y || px.x >= r.z || px.y >= r.w)
            continue;
        int2 p = px - params.shift[i].xy;
        if (p.x >= r.x && p.y >= r.y && p.x < r.z && p.y < r.w)
        {
            c = p / params.cell;
            return true;
        }
        int4 e = params.edge[i];
        p = px - e.xy;
        c = p / params.cell;
        blank = e.z > e.w || p.x < 0 || p.y < 0 || c.x >= params.grid.x || c.y < e.z || c.y > e.w;
        return true;
    }
    return false;
}

[shader("fragment")]
float4 fragment_main(float4 frag : SV_Position) : SV_Target
{
    int2 px = int2(int(frag.x - view.origin.x), int(view.viewport.y - (frag.y - view.origin.y))) - view.border;
    int2 c;
    bool blank;
    if (region_cell(px, c, blank))
    {
        if (blank) discard;
    }
    else
    {
        c = max(px, int2(0, 0)) / params.cell;
        if (params.extend != 0)
            c = clamp(c, int2(0, 0), params.grid - 1);
        else if (px.x < 0 || px.y < 0 || c.x >= params.grid.x || c.y >= params.grid.y)
            discard;
    }
    float4 v = unpackUnorm4x8ToFloat(cells[c.y * params.grid.x + c.x]);
    if (v.a == 0.0) discard;
    return premultiplied(v);
}
