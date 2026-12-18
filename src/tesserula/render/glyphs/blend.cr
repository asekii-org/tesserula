# COLR v1 composite modes on premultiplied RGBA buffers: Porter-Duff
# operators and the W3C compositing spec's blend modes.
module Tesserula::Render::Blend
  alias Mode = Glyphs::CompositeMode
  alias RGB = {Float64, Float64, Float64}

  # Composites *src* onto *dst* with *mode*; the result replaces *dst*.
  def self.composite(mode : Mode, src : Slice(Float32), dst : Slice(Float32)) : Nil
    (dst.size // 4).times do |i|
      k = i * 4
      sa = src[k + 3].to_f64
      da = dst[k + 3].to_f64
      next if sa <= 0 && da <= 0 && mode != Mode::Clear
      s = {src[k].to_f64, src[k + 1].to_f64, src[k + 2].to_f64}
      d = {dst[k].to_f64, dst[k + 1].to_f64, dst[k + 2].to_f64}
      r, a = pixel(mode, s, sa, d, da)
      dst[k] = r[0].clamp(0.0, 1.0).to_f32
      dst[k + 1] = r[1].clamp(0.0, 1.0).to_f32
      dst[k + 2] = r[2].clamp(0.0, 1.0).to_f32
      dst[k + 3] = a.clamp(0.0, 1.0).to_f32
    end
  end

  private def self.porter_duff(s : RGB, sa : Float64, fs : Float64, d : RGB, da : Float64, fd : Float64) : {RGB, Float64}
    { {s[0] * fs + d[0] * fd, s[1] * fs + d[1] * fd, s[2] * fs + d[2] * fd}, sa * fs + da * fd }
  end

  private def self.pixel(mode : Mode, s : RGB, sa : Float64, d : RGB, da : Float64) : {RGB, Float64}
    case mode
    in .clear?     then { {0.0, 0.0, 0.0}, 0.0 }
    in .src?       then {s, sa}
    in .dest?      then {d, da}
    in .src_over?  then porter_duff(s, sa, 1.0, d, da, 1 - sa)
    in .dest_over? then porter_duff(s, sa, 1 - da, d, da, 1.0)
    in .src_in?    then porter_duff(s, sa, da, d, da, 0.0)
    in .dest_in?   then porter_duff(s, sa, 0.0, d, da, sa)
    in .src_out?   then porter_duff(s, sa, 1 - da, d, da, 0.0)
    in .dest_out?  then porter_duff(s, sa, 0.0, d, da, 1 - sa)
    in .src_atop?  then porter_duff(s, sa, da, d, da, 1 - sa)
    in .dest_atop? then porter_duff(s, sa, 1 - da, d, da, sa)
    in .xor?       then porter_duff(s, sa, 1 - da, d, da, 1 - sa)
    in .plus?
      { {Math.min(1.0, s[0] + d[0]), Math.min(1.0, s[1] + d[1]), Math.min(1.0, s[2] + d[2])}, Math.min(1.0, sa + da) }
    in .hsl_hue?, .hsl_saturation?, .hsl_color?, .hsl_luminosity?
      mix(s, sa, d, da, non_separable(mode, unpremul(s, sa), unpremul(d, da)))
    in .screen?, .overlay?, .darken?, .lighten?, .color_dodge?, .color_burn?, .hard_light?,
       .soft_light?, .difference?, .exclusion?, .multiply?
      cs = unpremul(s, sa)
      cb = unpremul(d, da)
      mix(s, sa, d, da, {separable(mode, cb[0], cs[0]), separable(mode, cb[1], cs[1]), separable(mode, cb[2], cs[2])})
    end
  end

  private def self.unpremul(c : RGB, a : Float64) : RGB
    a > 0 ? {c[0] / a, c[1] / a, c[2] / a} : {0.0, 0.0, 0.0}
  end

  # co = cs (1 - ab) + cb (1 - as) + as ab B(Cb, Cs); ao = as + ab - as ab.
  private def self.mix(s : RGB, sa : Float64, d : RGB, da : Float64, b : RGB) : {RGB, Float64}
    both = sa * da
    { {s[0] * (1 - da) + d[0] * (1 - sa) + both * b[0],
       s[1] * (1 - da) + d[1] * (1 - sa) + both * b[1],
       s[2] * (1 - da) + d[2] * (1 - sa) + both * b[2]}, sa + da - both }
  end

  private def self.separable(mode : Mode, cb : Float64, cs : Float64) : Float64
    case mode
    when .multiply? then cb * cs
    when .screen?   then cb + cs - cb * cs
    when .overlay?  then hard_light(cs: cb, cb: cs)
    when .darken?   then Math.min(cb, cs)
    when .lighten?  then Math.max(cb, cs)
    when .color_dodge?
      if cb == 0
        0.0
      elsif cs >= 1
        1.0
      else
        Math.min(1.0, cb / (1 - cs))
      end
    when .color_burn?
      if cb >= 1
        1.0
      elsif cs <= 0
        0.0
      else
        1 - Math.min(1.0, (1 - cb) / cs)
      end
    when .hard_light? then hard_light(cs: cs, cb: cb)
    when .soft_light?
      if cs <= 0.5
        cb - (1 - 2 * cs) * cb * (1 - cb)
      else
        dd = cb <= 0.25 ? ((16 * cb - 12) * cb + 4) * cb : Math.sqrt(cb)
        cb + (2 * cs - 1) * (dd - cb)
      end
    when .difference? then (cb - cs).abs
    when .exclusion?  then cb + cs - 2 * cb * cs
    else                   cs
    end
  end

  private def self.hard_light(cs : Float64, cb : Float64) : Float64
    cs <= 0.5 ? cb * 2 * cs : (cb + (2 * cs - 1)) - cb * (2 * cs - 1)
  end

  private def self.non_separable(mode : Mode, cs : RGB, cb : RGB) : RGB
    case mode
    when .hsl_hue?        then set_lum(set_sat(cs, sat(cb)), lum(cb))
    when .hsl_saturation? then set_lum(set_sat(cb, sat(cs)), lum(cb))
    when .hsl_color?      then set_lum(cs, lum(cb))
    else                       set_lum(cb, lum(cs))
    end
  end

  private def self.lum(c : RGB) : Float64
    0.3 * c[0] + 0.59 * c[1] + 0.11 * c[2]
  end

  private def self.clip_color(c : RGB) : RGB
    l = lum(c)
    n = Math.min(c[0], Math.min(c[1], c[2]))
    x = Math.max(c[0], Math.max(c[1], c[2]))
    r, g, b = c
    if n < 0 && l - n != 0
      r, g, b = l + (r - l) * l / (l - n), l + (g - l) * l / (l - n), l + (b - l) * l / (l - n)
    end
    if x > 1 && x - l != 0
      r, g, b = l + (r - l) * (1 - l) / (x - l), l + (g - l) * (1 - l) / (x - l), l + (b - l) * (1 - l) / (x - l)
    end
    {r, g, b}
  end

  private def self.set_lum(c : RGB, l : Float64) : RGB
    d = l - lum(c)
    clip_color({c[0] + d, c[1] + d, c[2] + d})
  end

  private def self.sat(c : RGB) : Float64
    Math.max(c[0], Math.max(c[1], c[2])) - Math.min(c[0], Math.min(c[1], c[2]))
  end

  # The color with saturation *s*: its largest component s, smallest 0,
  # the middle one scaled.
  private def self.set_sat(c : RGB, s : Float64) : RGB
    idx = {0, 1, 2}.to_a.sort_by! { |i| c[i] }
    lo, mid, hi = idx
    out = [0.0, 0.0, 0.0]
    if c[hi] > c[lo]
      out[mid] = (c[mid] - c[lo]) * s / (c[hi] - c[lo])
      out[hi] = s
    end
    {out[0], out[1], out[2]}
  end
end
