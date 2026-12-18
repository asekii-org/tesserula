# :nodoc:
# Big-endian reads at absolute offsets of a table; reading past its end
# raises a malformed payload error.
struct Tesserula::Render::Glyphs::Reader
  getter data : Bytes

  def initialize(@data : Bytes)
  end

  def size : Int32
    @data.size
  end

  def check(pos : Int, n : Int) : Nil
    Glyphs.malformed unless 0 <= pos && n >= 0 && pos.to_i64 + n <= @data.size
  end

  def u8(pos : Int) : UInt8
    check(pos, 1)
    @data[pos]
  end

  def u16(pos : Int) : UInt16
    check(pos, 2)
    (@data[pos].to_u16 << 8) | @data[pos + 1]
  end

  def i16(pos : Int) : Int16
    u16(pos).to_i16!
  end

  def u24(pos : Int) : UInt32
    check(pos, 3)
    (@data[pos].to_u32 << 16) | (@data[pos + 1].to_u32 << 8) | @data[pos + 2]
  end

  def u32(pos : Int) : UInt32
    check(pos, 4)
    (@data[pos].to_u32 << 24) | (@data[pos + 1].to_u32 << 16) | (@data[pos + 2].to_u32 << 8) | @data[pos + 3]
  end

  def i32(pos : Int) : Int32
    u32(pos).to_i32!
  end

  # F2DOT14 as a float.
  def f2dot14(pos : Int) : Float64
    i16(pos) / 16384.0
  end

  # 16.16 fixed as a float.
  def fixed(pos : Int) : Float64
    i32(pos) / 65536.0
  end

  def slice(pos : Int, n : Int) : Bytes
    check(pos, n)
    @data[pos, n]
  end
end
