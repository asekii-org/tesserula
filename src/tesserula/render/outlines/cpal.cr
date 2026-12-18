# The first palette of an OpenType `CPAL` table: colors as RGBA (red in
# the low byte, straight alpha).
module Tesserula::Render::Glyphs::CPAL
  def self.parse(data : Bytes) : Array(UInt32)
    return [] of UInt32 if data.empty?
    r = Reader.new(data)
    entries = r.u16(2).to_i32
    palettes = r.u16(4).to_i32
    records = r.u16(6).to_i32
    offset = r.u32(8).to_i64
    Glyphs.malformed if palettes == 0 && entries > 0
    first = palettes > 0 ? r.u16(12).to_i32 : 0
    Glyphs.malformed if first + entries > records
    Array(UInt32).new(entries) do |i|
      pos = offset + (first + i) * 4
      b, g, rd, a = r.u8(pos), r.u8(pos + 1), r.u8(pos + 2), r.u8(pos + 3)
      rd.to_u32 | (g.to_u32 << 8) | (b.to_u32 << 16) | (a.to_u32 << 24)
    end
  end
end
