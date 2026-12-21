cbuffer Globals : register(b0) {
    float2 viewport_size;
    float  opacity;
    float  _pad0;
    float2 tex_size;
    float2 _pad1;
};

Texture2D<float4> bound_tex : register(t0);
SamplerState      atlas_samp : register(s0);

struct VS_In {
    float4 dst_rect     : DST_RECT;
    float4 src_rect     : SRC_RECT;
    float4 color0       : COLOR0;
    float4 color1       : COLOR1;
    float4 color2       : COLOR2;
    float4 color3       : COLOR3;
    float4 corner_radii : CORNER_RADII;
    float4 style_params : STYLE_PARAMS; // x=border_thickness, y=edge_softness, z=tex_mode, w=shear
};

struct PS_In {
    float4 pos          : SV_POSITION;
    float2 pixel_pos    : PIXEL_POS;
    float2 dst_center   : DST_CENTER;
    float2 dst_half     : DST_HALF;
    float2 uv           : TEXCOORD0;
    float4 color        : COLOR0;
    float4 corner_radii : CORNER_RADII;
    float4 style_params : STYLE_PARAMS;
};

PS_In vs_main(VS_In inst, uint vid : SV_VertexID) {
    // 0: TL, 1: BL, 2: TR, 3: BR (triangle strip)
    float2 corner_t = float2((vid & 2) != 0 ? 1.0 : 0.0, (vid & 1) != 0 ? 1.0 : 0.0);

    float2 dst_p0 = inst.dst_rect.xy;
    float2 dst_p1 = inst.dst_rect.zw;
    float  tex_mode = inst.style_params.z;

    float2 dst_center;
    float2 dst_half;
    float2 pixel_pos;
    if (tex_mode >= 3.5 && tex_mode < 4.5) {
        // Capsule line segment SDF: dst_rect stores endpoints (p0, p1), style_params.x stores radius.
        float pad = inst.style_params.x + max(inst.style_params.y, 0.5) + 1.0;
        float2 bmin = min(dst_p0, dst_p1) - pad;
        float2 bmax = max(dst_p0, dst_p1) + pad;
        pixel_pos = lerp(bmin, bmax, corner_t);
        dst_center = dst_p0;
        dst_half = dst_p1;
    } else {
        float2 dst_size = dst_p1 - dst_p0;
        dst_center = 0.5 * (dst_p0 + dst_p1);
        dst_half = 0.5 * abs(dst_size);
        pixel_pos = lerp(dst_p0, dst_p1, corner_t);
        if (tex_mode >= 4.5) {
            // Top-sloped trapezoid: shear top-right vertex only so bottom edge stays flat.
            pixel_pos.y += corner_t.x * (1.0 - corner_t.y) * inst.style_params.w;
        } else {
            pixel_pos.y += corner_t.x * inst.style_params.w;
        }
    }

    float2 ndc;
    ndc.x = (pixel_pos.x / max(viewport_size.x, 1.0)) * 2.0 - 1.0;
    ndc.y = 1.0 - (pixel_pos.y / max(viewport_size.y, 1.0)) * 2.0;

    float2 src_pos = lerp(inst.src_rect.xy, inst.src_rect.zw, corner_t);
    float2 uv = src_pos / max(tex_size, float2(1.0, 1.0));

    float4 colors[4] = { inst.color0, inst.color1, inst.color2, inst.color3 };

    PS_In out_v;
    out_v.pos = float4(ndc, 0.0, 1.0);
    out_v.pixel_pos = pixel_pos;
    out_v.dst_center = dst_center;
    out_v.dst_half = dst_half;
    out_v.uv = uv;
    out_v.color = colors[vid & 3];
    out_v.corner_radii = inst.corner_radii;
    out_v.style_params = inst.style_params;
    return out_v;
}

float rect_sdf(float2 sample_pos, float2 half_size, float r) {
    float2 q = abs(sample_pos) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float srgb_to_linear_ch(float c) {
    return (c <= 0.04045) ? (c / 12.92) : pow(max((c + 0.055) / 1.055, 0.0), 2.4);
}

float4 ps_main(PS_In inp) : SV_TARGET {
    float border_thickness = inp.style_params.x;
    float edge_softness    = inp.style_params.y;
    float tex_mode         = inp.style_params.z;

    if (tex_mode >= 3.5 && tex_mode < 4.5) {
        float2 a  = inp.dst_center;
        float2 b  = inp.dst_half;
        float2 pa = inp.pixel_pos - a;
        float2 ba = b - a;
        float  h  = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
        float  d  = length(pa - ba * h) - border_thickness;
        float  aa = max(edge_softness, 0.5);
        float  alpha = 1.0 - smoothstep(-aa, aa, d);
        if (alpha < 0.001) {
            discard;
        }
        float4 col = inp.color;
        col.a *= alpha * opacity;
        return col;
    }
    if (tex_mode >= 4.5) {
        return float4(inp.color.rgb, inp.color.a * opacity);
    }

    float2 p = inp.pixel_pos - inp.dst_center;
    float r_top = (p.x < 0.0) ? inp.corner_radii.x : inp.corner_radii.y;
    float r_bot = (p.x < 0.0) ? inp.corner_radii.z : inp.corner_radii.w;
    float r = (p.y < 0.0) ? r_top : r_bot;
    r = clamp(r, 0.0, min(inp.dst_half.x, inp.dst_half.y));

    float softness = max(edge_softness, 0.5);
    // Keep 1px axis-aligned rects/borders razor-sharp when softness <= 0.75;
    // inset soft shadows (edge_softness > 0.75) so smooth falloff stays inside the quad.
    float inset = (edge_softness > 0.75) ? softness : ((r > 0.0) ? 0.5 : 0.0);

    float sdf_alpha = 1.0;
    if (r > 0.0 || edge_softness > 0.75 || border_thickness > 0.0) {
        float2 outer_half = max(inp.dst_half - inset, 0.0);
        float  outer_r    = clamp(r, 0.0, min(outer_half.x, outer_half.y));
        float  d_outer    = rect_sdf(p, outer_half, outer_r);
        float  outer_t    = 1.0 - smoothstep(-softness, softness, d_outer);
        sdf_alpha *= outer_t;
    }

    if (border_thickness > 0.0) {
        float2 inner_half = max(inp.dst_half - inset - border_thickness, 0.0);
        float  inner_r    = clamp(max(r - border_thickness, 0.0), 0.0, min(inner_half.x, inner_half.y));
        float  d_inner    = rect_sdf(p, inner_half, inner_r);
        float  border_t   = smoothstep(-0.5, 0.5, d_inner);
        sdf_alpha *= border_t;
    }

    if (sdf_alpha < 0.001) {
        discard;
    }

    float4 albedo = float4(1.0, 1.0, 1.0, 1.0);
    if (tex_mode < 0.5) {
        albedo.a = bound_tex.Sample(atlas_samp, inp.uv).r;
    } else if (tex_mode >= 1.5 && tex_mode < 2.5) {
        float4 texel = bound_tex.Sample(atlas_samp, inp.uv);
        albedo = float4(
            srgb_to_linear_ch(texel.r),
            srgb_to_linear_ch(texel.g),
            srgb_to_linear_ch(texel.b),
            texel.a
        );
    } else if (tex_mode >= 2.5) {
        albedo = bound_tex.Sample(atlas_samp, inp.uv);
    }

    float4 col = inp.color;
    col.rgb *= albedo.rgb;
    col.a   *= albedo.a * sdf_alpha * opacity;
    return col;
}
