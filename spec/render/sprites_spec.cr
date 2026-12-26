require "digest/sha1"
require "spec"
require "../../src/tesserula/render"

private alias Render = Tesserula::Render

# Cell width, cell height and line thickness.
private CELLS = [{10, 20, 1}, {9, 19, 2}, {7, 15, 1}, {24, 11, 3}]

# SHA-1 of the pixels of each block of code points, in every size of `CELLS`,
# one and two cells wide, regular and bold.
private DIGESTS = {
  (0x2500..0x257F)     => "bed69fe70677a8ddeedef92d7a5bc9254eb7215d",
  (0x2580..0x259F)     => "5041b8ae8159f6cfa60fcc97f5d35e1bf232b128",
  (0x25E2..0x25FF)     => "bd3df2c539471e9f822c0d9b83c2d673d179270b",
  (0x2800..0x28FF)     => "da7d15f99e639cc190f0e1e2276b655324f5a083",
  (0xE0B0..0xE0D4)     => "0cdeb0a269b307a8741d01b663386e8b54018f8c",
  (0xF5D0..0xF60D)     => "200cede5692e923068d80f936578cbeb64883030",
  (0x1CC1B..0x1CEAF)   => "23c452dd800eeb633e1e320a73e6ad1ce0d62168",
  (0x1FB00..0x1FBEF)   => "9052a58e3549d0437c1f8b3fe422fe6ec80c9d0f",
  (0x100000..0x10000B) => "1e4e6febba424b2dbf3d98b94bbdd58864a27093",
}

private def canvas(w : Int32, h : Int32, t : Int32) : Render::SpriteCanvas
  metrics = Render::Font::Metrics.new(w, h, h * 3 // 4, Math.min(h - 1, h * 3 // 4 + 2), t, h // 2, t, 0, t, 2, h, t)
  Render::SpriteCanvas.new(metrics, t)
end

private def add(digest : Digest::SHA1, bitmap) : Nil
  return digest.update("blank") unless bitmap
  digest.update("#{bitmap.width} #{bitmap.height} #{bitmap.left} #{bitmap.top} ")
  digest.update(bitmap.data)
end

describe Render::SpriteCanvas do
  DIGESTS.each do |codes, expected|
    it "draws U+#{codes.begin.to_s(16).upcase} to U+#{codes.end.to_s(16).upcase} to the pixel" do
      digest = Digest::SHA1.new
      CELLS.each do |w, h, t|
        sprites = canvas(w, h, t)
        codes.each do |cp|
          next unless Render::SpriteCanvas.covers?(cp.to_u32)
          {1, 2}.each { |cells| {false, true}.each { |bold| add(digest, sprites.glyph(cp.to_u32, cells, bold)) } }
        end
      end
      digest.hexfinal.should eq expected
    end
  end

  it "draws the decorations to the pixel" do
    digest = Digest::SHA1.new
    CELLS.each do |w, h, t|
      sprites = canvas(w, h, t)
      Render::Sprite.each { |sprite| add(digest, sprites.draw(sprite)) }
    end
    digest.hexfinal.should eq "51f155de92e32a3563559c50b5d84996aee1b03b"
  end

  it "covers only what it draws" do
    covered = (0x20_u32..0x10FFFF_u32).select { |cp| Render::SpriteCanvas.covers?(cp) }
    covered.size.should eq 1097
    covered.all? { |cp| DIGESTS.keys.any?(&.includes?(cp.to_i)) }.should be_true
  end

  it "knows braille" do
    Render::SpriteCanvas.braille?(0x2800_u32).should be_true
    Render::SpriteCanvas.braille?(0x28FF_u32).should be_true
    Render::SpriteCanvas.braille?(0x2900_u32).should be_false
  end
end
