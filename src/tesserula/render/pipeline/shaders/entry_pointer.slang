
[shader("fragment")]
float4 tesserula_main(float4 tesserula_position : SV_Position) : SV_Target
{
    let pos = tesserula_position.xy / tesserula_params.size;
    return float4(pointer_map(pos, tesserula_params.data), 0.0f, 1.0f);
}
