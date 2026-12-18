module Tesserula::Render::Glyphs
  # A registered glyph: its outlines (outline 0 is the glyph for `glyf`),
  # the color paint graph (nil for `glyf`), its raw tables and how it is
  # laid out: units per em, authored advance and line height, cells, size
  # mode, alignment and padding (top, right, bottom, left fractions).
  # *serial* is unique per registration.
  class Registration
    getter cp : UInt32
    getter format : Format
    getter outlines : Array(Outline)
    getter colr : COLR?
    getter tables : Tables
    getter upm : Int32
    getter aw : Int32
    getter lh : Int32
    getter width : Int32
    getter size : SizeMode
    getter halign : HAlign
    getter valign : VAlign
    getter pad : {Float64, Float64, Float64, Float64}
    getter serial : UInt64

    def initialize(@cp, @format, @outlines, @colr, @tables, @upm, @aw, @lh, @width, @size, @halign, @valign, @pad, @serial)
    end

    # Parses a decoded *payload* of *format* into outlines, the paint graph
    # and its tables; raises `Error` with the reply's reason.
    def self.parse_payload(format : Format, payload : Bytes) : {Array(Outline), COLR?, Tables}
      raise Error.new(Reason::UnsupportedFormat) if format.vg?
      raise Error.new(Reason::PayloadTooLarge) if payload.size > MAX_PAYLOAD
      malformed if payload.empty?
      return {[Outline.parse(payload)], nil, Tables.new([payload], Bytes.empty, Bytes.empty)} if format.glyf?
      r = Reader.new(payload)
      n = r.u16(0).to_i32
      malformed unless 1 <= n <= MAX_OUTLINES
      pos = 2
      total = 0
      records = Array(Bytes).new(n)
      outlines = Array(Outline).new(n) do
        len = r.u16(pos).to_i32
        records << r.slice(pos + 2, len)
        o = Outline.parse(records.last)
        pos += 2 + len
        total += o.points.size
        raise Error.new(Reason::OutlineTooLarge) if total > MAX_TOTAL_POINTS
        o
      end
      colr_len = r.u16(pos).to_i32
      malformed if colr_len == 0
      colr = r.slice(pos + 2, colr_len)
      pos += 2 + colr_len
      cpal_len = r.u16(pos).to_i32
      cpal = r.slice(pos + 2, cpal_len)
      malformed unless pos + 2 + cpal_len == payload.size
      {outlines, COLR.parse(colr, cpal, outlines.size, format.colrv0? ? 0 : 1), Tables.new(records, colr, cpal)}
    end

    private def self.malformed : NoReturn
      Glyphs.malformed
    end
  end
end
