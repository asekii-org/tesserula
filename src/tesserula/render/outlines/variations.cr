# :nodoc:
# The deltas of a COLR v1 table's variable paints: its DeltaSetIndexMap
# and ItemVariationStore, evaluated at normalized axis coordinates (all
# zero, the default instance: a registration carries no axis values).
class Tesserula::Render::Glyphs::Variations
  NO_VARIATION = 0xffffffff_u32

  EMPTY = new(nil, [] of Float64, [] of {Array(Int32), Array(Array(Int32))})

  # *map*: outer/inner index per variation index (nil: the index itself);
  # *scalars*: the scalar of each region; *data*: per item variation
  # data, its region indices and delta sets.
  def initialize(@map : Array({Int32, Int32})?, @scalars : Array(Float64),
                 @data : Array({Array(Int32), Array(Array(Int32))}))
  end

  # The delta of variation index *base* + *n* (0 without variation), in
  # the field's raw units.
  def delta(base : UInt32, n : Int32) : Float64
    return 0.0 if base == NO_VARIATION || @data.empty?
    idx = base.to_i64 + n
    outer, inner = if map = @map
                     return 0.0 if map.empty?
                     map[Math.min(idx, map.size - 1).to_i32]
                   else
                     {(idx >> 16).to_i32, (idx & 0xffff).to_i32}
                   end
    return 0.0 unless (d = @data[outer]?) && (set = d[1][inner]?)
    sum = 0.0
    d[0].each_with_index do |region, k|
      s = @scalars[region]? || 0.0
      sum += s * set[k] if s != 0.0
    end
    sum
  end

  def self.parse(colr : Reader, map_off : UInt32, store_off : UInt32, coords : Array(Float64)? = nil) : Variations
    return EMPTY if store_off == 0
    map = map_off == 0 ? nil : parse_map(colr, map_off.to_i64)
    base = store_off.to_i64
    Glyphs.malformed unless colr.u16(base) == 1
    regions_off = base + colr.u32(base + 2)
    count = colr.u16(base + 6).to_i32
    axes = colr.u16(regions_off).to_i32
    nregions = colr.u16(regions_off + 2).to_i32
    at = coords || Array(Float64).new(axes, 0.0)
    scalars = Array(Float64).new(nregions) do |ri|
      scalar = 1.0
      axes.times do |ai|
        p = regions_off + 4 + (ri * axes + ai) * 6
        scalar *= axis_scalar(colr.f2dot14(p), colr.f2dot14(p + 2), colr.f2dot14(p + 4), at[ai]? || 0.0)
      end
      scalar
    end
    data = Array({Array(Int32), Array(Array(Int32))}).new(count) do |i|
      parse_data(colr, base + colr.u32(base + 8 + i * 4))
    end
    new(map, scalars, data)
  end

  # OpenType's region scalar of one axis at coordinate *v*.
  private def self.axis_scalar(start : Float64, peak : Float64, stop : Float64, v : Float64) : Float64
    return 1.0 if peak == 0.0 || start > peak || peak > stop || (start < 0.0 && stop > 0.0)
    return 1.0 if v == peak
    return 0.0 if v <= start || v >= stop
    v < peak ? (v - start) / (peak - start) : (stop - v) / (stop - peak)
  end

  private def self.parse_map(r : Reader, pos : Int64) : Array({Int32, Int32})
    format = r.u8(pos)
    entry = r.u8(pos + 1)
    count, data = case format
                  when 0 then {r.u16(pos + 2).to_i32, pos + 4}
                  when 1 then {r.u32(pos + 2).to_i32, pos + 6}
                  else        Glyphs.malformed
                  end
    size = ((entry >> 4) & 3) + 1
    inner_bits = (entry & 0x0f) + 1
    Glyphs.malformed if count.to_i64 * size > r.size
    Array({Int32, Int32}).new(count) do |i|
      v = 0_u32
      size.times { |k| v = (v << 8) | r.u8(data + i * size + k) }
      {(v >> inner_bits).to_i32, (v & ((1_u32 << inner_bits) - 1)).to_i32}
    end
  end

  private def self.parse_data(r : Reader, pos : Int64) : {Array(Int32), Array(Array(Int32))}
    items = r.u16(pos).to_i32
    word = r.u16(pos + 2)
    long = word & 0x8000 != 0
    words = (word & 0x7fff).to_i32
    nreg = r.u16(pos + 4).to_i32
    Glyphs.malformed if words > nreg
    regions = Array(Int32).new(nreg) { |i| r.u16(pos + 6 + i * 2).to_i32 }
    at = pos + 6 + nreg * 2
    big, small = long ? {4, 2} : {2, 1}
    row = words * big + (nreg - words) * small
    Glyphs.malformed if items.to_i64 * row > r.size
    sets = Array(Array(Int32)).new(items) do |i|
      p = at + i * row
      Array(Int32).new(nreg) do |k|
        if k < words
          q = p + k * big
          long ? r.i32(q) : r.i16(q).to_i32
        else
          q = p + words * big + (k - words) * small
          long ? r.i16(q).to_i32 : r.u8(q).to_i8!.to_i32
        end
      end
    end
    {regions, sets}
  end
end
