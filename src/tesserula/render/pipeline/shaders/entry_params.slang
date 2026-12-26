

struct TesserulaParams
{
    KittyCustomShaderData data;
    float4 viewport;
    float4 source;
    float2 size;
    float progress;
    int group;
};

[[vk::binding(6)]]
ConstantBuffer<TesserulaParams> tesserula_params;
