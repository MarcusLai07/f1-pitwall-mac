// The map's shaders, compiled at runtime (MTLDevice.makeLibrary(source:)): Xcode 26+ ships the
// Metal compiler as a separate download, and compiling here keeps the build free of it. It's a
// few milliseconds, once per launch.
//
// Every struct is made of float4s only, so the Swift side (MapScene.swift) lays out identically.

enum MapShaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4x4 mvp;
    float4 view;   // viewport width, height (px), px per point, atlas font size (px)
    float4 atlas;  // atlas width, height, cell width, height (px)
    float4 misc;   // atlas columns
};

// ---------- flat triangles: road, wall, start line ----------

struct FlatVertex { float4 pos; float4 color; };
struct FlatOut { float4 position [[position]]; float4 color; };

vertex FlatOut flat_vs(uint vid [[vertex_id]],
                       const device FlatVertex* v [[buffer(0)]],
                       constant Uniforms& u [[buffer(1)]]) {
    FlatOut o;
    o.position = u.mvp * float4(v[vid].pos.xyz, 1.0);
    o.color = v[vid].color;
    return o;
}

fragment float4 flat_fs(FlatOut in [[stage_in]]) {
    return float4(in.color.rgb * in.color.a, in.color.a);
}

// ---------- screen-width lines: track edges, zones, pit lane, grid ----------

struct Segment {
    float4 a;      // xyz, distance along the line
    float4 b;
    float4 ca;     // colour at a
    float4 cb;
    float4 style;  // width (pt), dash, gap (world units, 0 = solid), unused
};

struct LineOut {
    float4 position [[position]];
    float4 color;
    float dist;
    float across;
    float halfWidth;
    float dash;
    float gap;
};

vertex LineOut line_vs(uint vid [[vertex_id]], uint iid [[instance_id]],
                       const device Segment* segs [[buffer(0)]],
                       constant Uniforms& u [[buffer(1)]]) {
    Segment s = segs[iid];
    LineOut o;
    bool end = (vid & 1) != 0;
    float side = (vid & 2) ? 1.0 : -1.0;
    o.color = end ? s.cb : s.ca;
    o.dist = end ? s.b.w : s.a.w;
    o.dash = s.style.y;
    o.gap = s.style.z;
    float hw = s.style.x * u.view.z * 0.5;
    o.halfWidth = hw;
    float4 pa = u.mvp * float4(s.a.xyz, 1.0);
    float4 pb = u.mvp * float4(s.b.xyz, 1.0);
    if (pa.w < 1e-4 || pb.w < 1e-4) {
        // Behind the camera: drop the segment
        o.position = float4(0.0, 0.0, 2.0, 1.0);
        o.across = 0.0;
        return o;
    }
    float2 halfView = u.view.xy * 0.5;
    float2 sa = pa.xy / pa.w * halfView;
    float2 sb = pb.xy / pb.w * halfView;
    float2 d = sb - sa;
    float len = length(d);
    float2 dir = len > 1e-5 ? d / len : float2(1.0, 0.0);
    float2 n = float2(-dir.y, dir.x);
    float ext = hw + 1.0;
    float4 p = end ? pb : pa;
    // Widen across the line, and run a little past each end so joints close up
    float2 off = n * side * ext + dir * (end ? 1.0 : -1.0) * min(ext, hw * 0.5 + 1.0);
    p.xy += off / halfView * p.w;
    o.position = p;
    o.across = side * ext;
    return o;
}

fragment float4 line_fs(LineOut in [[stage_in]]) {
    if (in.dash > 0.0 && fmod(in.dist, in.dash + in.gap) > in.dash) discard_fragment();
    float a = in.color.a * clamp(in.halfWidth + 0.5 - abs(in.across), 0.0, 1.0);
    return float4(in.color.rgb * a, a);
}

// ---------- text atlas ----------

static float2 cellCenter(float cell, constant Uniforms& u) {
    float cols = u.misc.x;
    float col = fmod(cell, cols);
    float row = floor(cell / cols);
    return float2((col + 0.5) * u.atlas.z, (row + 0.5) * u.atlas.w);
}

// Coverage of the text in `cell` at `local` (px from the text's centre, y up), `k` screen px per atlas px
static float textCoverage(texture2d<float> atlas, sampler smp, float cell, float2 local, float k, constant Uniforms& u) {
    float2 q = float2(local.x, -local.y) / k;
    if (abs(q.x) > u.atlas.z * 0.5 - 1.0 || abs(q.y) > u.atlas.w * 0.5 - 1.0) return 0.0;
    float2 uv = (cellCenter(cell, u) + q) / u.atlas.xy;
    return atlas.sample(smp, uv).r;
}

// Source-over for premultiplied colours
static float4 over(float4 top, float4 under) {
    return top + under * (1.0 - top.a);
}

// ---------- cars: team-coloured dots carrying their number, and the driver's code beside ----------
// One sprite per car (dot and tag together), so cars stack in race order like the extension's.

struct Car {
    float4 pos;    // world xyz, dot diameter (pt)
    float4 color;  // team colour, opacity
    float4 flags;  // selected, overtake ring, dark text, number cell
    float4 text;   // number font (pt), tag cell (-1 = no tag), tag text width (atlas px), tag font (pt)
};

struct DotOut {
    float4 position [[position]];
    float2 local;
    float radius;
    float4 color;
    float selected;
    float overtake;
    float darkText;
    float cell;
    float k;
    float tagCell;
    float tagK;
    float2 tagHalf;
    float tagCenter;
};

vertex DotOut dot_vs(uint vid [[vertex_id]], uint iid [[instance_id]],
                     const device Car* cars [[buffer(0)]],
                     constant Uniforms& u [[buffer(1)]]) {
    Car c = cars[iid];
    DotOut o;
    float s = u.view.z;
    float r = c.pos.w * 0.5 * s;
    float ext = r + 8.0 * s; // room for the rings and the shadow
    o.tagCell = c.text.y;
    o.tagK = c.text.w * s / u.view.w;
    float tagW = c.text.y >= 0.0 ? c.text.z * o.tagK + 8.0 * s : 0.0;
    o.tagHalf = float2(tagW, c.text.w * s * 1.5) * 0.5;
    o.tagCenter = r + 3.0 * s + o.tagHalf.x;
    float right = c.text.y >= 0.0 ? max(ext, o.tagCenter + o.tagHalf.x + 1.0) : ext;
    float2 local = float2((vid & 1) ? right : -ext, (vid & 2) ? ext : -ext);
    float4 p = u.mvp * float4(c.pos.xyz, 1.0);
    o.local = local;
    o.radius = r;
    o.color = c.color;
    o.selected = c.flags.x;
    o.overtake = c.flags.y;
    o.darkText = c.flags.z;
    o.cell = c.flags.w;
    o.k = c.text.x * s / u.view.w;
    if (p.w < 1e-4) {
        o.position = float4(0.0, 0.0, 2.0, 1.0);
        return o;
    }
    p.xy += local / (u.view.xy * 0.5) * p.w;
    p.z = 0.0;
    o.position = p;
    return o;
}

static float roundedBox(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - (halfSize - radius);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

fragment float4 dot_fs(DotOut in [[stage_in]],
                       texture2d<float> atlas [[texture(0)]],
                       sampler smp [[sampler(0)]],
                       constant Uniforms& u [[buffer(1)]]) {
    float s = u.view.z;
    float d = length(in.local);
    float r = in.radius;
    // Soft drop shadow, a little below
    float sd = length(in.local + float2(0.0, s));
    float shadow = 0.55 * (1.0 - smoothstep(r - s, r + 4.0 * s, sd));
    float4 col = float4(0.0, 0.0, 0.0, shadow);
    // Ring: green when the car can use Overtake Mode, white when selected, else a dark outline
    float4 ringColor = float4(0.0, 0.0, 0.0, 0.7);
    float ringW = 1.5;
    if (in.selected > 0.5) { ringColor = float4(1.0); ringW = 2.0; }
    if (in.overtake > 0.5) {
        ringColor = float4(0.133, 0.773, 0.369, 1.0);
        ringW = in.selected > 0.5 ? 4.0 : 2.5;
        float glow = 0.6 * (1.0 - smoothstep(r + ringW * s, r + (ringW + 5.0) * s, d));
        col = over(float4(0.133, 0.773, 0.369, 1.0) * glow, col);
    }
    float ring = clamp(r + ringW * s - d + 0.5, 0.0, 1.0);
    col = over(float4(ringColor.rgb * ringColor.a, ringColor.a) * ring, col);
    float fill = clamp(r - d + 0.5, 0.0, 1.0);
    col = over(float4(in.color.rgb, 1.0) * fill, col);
    float t = textCoverage(atlas, smp, in.cell, in.local, in.k, u) * fill;
    float3 tc = in.darkText > 0.5 ? float3(0.0) : float3(1.0);
    col = over(float4(tc, 1.0) * t, col);
    // The driver's code in a dark tag beside the dot, in the team colour
    if (in.tagCell >= 0.0) {
        float2 tl = in.local - float2(in.tagCenter, 0.0);
        float inside = clamp(0.5 - roundedBox(tl, in.tagHalf, 3.0 * s), 0.0, 1.0);
        col = over(float4(0.0, 0.0, 0.0, 0.8) * inside, col);
        float tt = textCoverage(atlas, smp, in.tagCell, tl, in.tagK, u) * inside;
        col = over(float4(in.color.rgb, 1.0) * tt, col);
    }
    return col * in.color.a;
}

// ---------- labels: corner numbers ----------

struct Label {
    float4 pos;     // world xyz, kind (0 = beside a dot, 1 = centred chip)
    float4 layout;  // x offset (pt), font size (pt), cell, text width (atlas px)
    float4 text;    // text colour
    float4 bg;      // background colour
    float4 border;  // border colour (alpha 0 = none)
    float4 extra;   // overall opacity, lift (pt, up), unused
};

struct LabelOut {
    float4 position [[position]];
    float2 local;   // px from the label's centre
    float2 halfSize;
    float k;
    float cell;
    float4 text;
    float4 bg;
    float4 border;
};

vertex LabelOut label_vs(uint vid [[vertex_id]], uint iid [[instance_id]],
                         const device Label* labels [[buffer(0)]],
                         constant Uniforms& u [[buffer(1)]]) {
    Label l = labels[iid];
    LabelOut o;
    float s = u.view.z;
    float k = l.layout.y * s / u.view.w;
    float w = l.layout.w * k + 8.0 * s;
    float h = l.layout.y * s * 1.5;
    float2 halfSize = float2(w, h) * 0.5;
    float2 center = float2(l.layout.x * s + (l.pos.w < 0.5 ? halfSize.x : 0.0), l.extra.y * s);
    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    float4 p = u.mvp * float4(l.pos.xyz, 1.0);
    o.local = corner * (halfSize + 1.0);
    o.halfSize = halfSize;
    o.k = k;
    o.cell = l.layout.z;
    o.text = l.text;
    o.bg = l.bg;
    o.border = float4(l.border.rgb, l.border.a * l.extra.x);
    o.bg.a *= l.extra.x;
    o.text.a *= l.extra.x;
    if (p.w < 1e-4) {
        o.position = float4(0.0, 0.0, 2.0, 1.0);
        return o;
    }
    p.xy += (center + o.local) / (u.view.xy * 0.5) * p.w;
    p.z = 0.0;
    o.position = p;
    return o;
}

fragment float4 label_fs(LabelOut in [[stage_in]],
                         texture2d<float> atlas [[texture(0)]],
                         sampler smp [[sampler(0)]],
                         constant Uniforms& u [[buffer(1)]]) {
    float s = u.view.z;
    float dist = roundedBox(in.local, in.halfSize, 3.5 * s);
    float inside = clamp(0.5 - dist, 0.0, 1.0);
    float4 col = float4(in.bg.rgb * in.bg.a, in.bg.a) * inside;
    if (in.border.a > 0.0) {
        float edge = clamp(0.5 - abs(dist + 0.5 * s), 0.0, 1.0) * clamp(s, 0.0, 1.0);
        col = over(float4(in.border.rgb * in.border.a, in.border.a) * edge, col);
    }
    float t = textCoverage(atlas, smp, in.cell, in.local, in.k, u) * inside;
    col = over(float4(in.text.rgb * in.text.a, in.text.a) * t, col);
    return col;
}
"""#
}
