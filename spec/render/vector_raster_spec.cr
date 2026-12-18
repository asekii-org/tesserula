require "spec"
require "../../src/tesserula/render"

private def raster : Tesserula::Render::GlyphRaster
  lib_ptr = Pointer(Tesserula::Render::LibFT::Library).null
  Tesserula::Render::LibFT.FT_Init_FreeType(pointerof(lib_ptr)).should eq 0
  Tesserula::Render::GlyphRaster.new(lib_ptr)
end

private def draw(payload : String, w = 10, h = 20, fg = 0xff0000ff_u32, vb = "0,0,10,20", fit = "stretch")
  vec = Tesserula::Glyphs::Vector.parse(payload.to_slice, vb, fit, nil)
  raster.render(vec, w, h, fg)
end

private def at(r : Tesserula::Render::GlyphRaster::Result, x : Int32, y : Int32) : Bytes
  x -= r.x
  y -= r.y
  return Bytes.new(r.gray ? 1 : 4) unless 0 <= x < r.w && 0 <= y < r.h
  n = r.gray ? 1 : 4
  r.data[(y * r.w + x) * n, n]
end

describe Tesserula::Render::GlyphRaster do
  it "fills foreground shapes as coverage" do
    r = draw("fill=nonzero,fg:M2 4H8V16H2z").not_nil!
    r.gray.should be_true
    {r.x, r.y, r.w, r.h}.should eq({2, 4, 6, 12})
    at(r, 5, 10)[0].should eq 255
    at(r, 1, 10)[0].should eq 0
  end

  it "applies foreground alpha" do
    r = draw("fill=nonzero,fg@0.5:M0 0H10V20H0z").not_nil!
    at(r, 5, 5)[0].should eq 128
  end

  it "fills by rule" do
    sq = "M0 0H10V20H0z M2 2H8V18H2z"
    at(draw("fill=nonzero,fg:#{sq}").not_nil!, 5, 10)[0].should eq 255
    at(draw("fill=evenodd,fg:#{sq}").not_nil!, 5, 10)[0].should eq 0
  end

  it "strokes with the given pen" do
    r = draw("stroke=2/butt,fg:M5 2V18").not_nil!
    {r.x, r.y, r.w, r.h}.should eq({4, 2, 2, 16})
    r = draw("stroke=2/square,fg:M5 2V18").not_nil!
    {r.y, r.h}.should eq({1, 18})
  end

  it "paints colors with the foreground opaque" do
    r = draw("fill=nonzero,#00ff00:M0 0H5V20H0z|fill=nonzero,fg@0.5:M5 0H10V20H5z").not_nil!
    r.gray.should be_false
    at(r, 2, 10).to_a.should eq [0, 255, 0, 255]
    at(r, 7, 10).to_a.should eq [255, 0, 0, 128]
  end

  it "composites src-over" do
    r = draw("fill=nonzero,#ff0000:M0 0H10V20H0z|fill=nonzero,#0000ff80:M0 0H10V20H0z").not_nil!
    at(r, 5, 5).to_a.should eq [127, 0, 128, 255]
  end

  it "clips the following layers" do
    r = draw("clip=1,nonzero:M0 0H5V20H0z|fill=nonzero,#ffffff:M0 0H10V20H0z|fill=nonzero,#ff0000:M0 0H10V2H0z").not_nil!
    at(r, 2, 10).to_a.should eq [255, 255, 255, 255]
    at(r, 7, 10).to_a.should eq [0, 0, 0, 0]
    at(r, 7, 1).to_a.should eq [255, 0, 0, 255]
  end

  it "interpolates gradients in straight color" do
    r = draw("fill=nonzero,lin(0 0 10 0/0 #ff000000/1 #ff0000):M0 0H10V20H0z").not_nil!
    px = at(r, 5, 10)
    px[0].should eq 255
    px[3].should eq 140 # t = 0.55 at the pixel center
    rad = draw("fill=nonzero,rad(5 10 0 5 10 5/0 #ffffff/1 #000000):M0 0H10V20H0z").not_nil!
    at(rad, 5, 10)[0].should eq 219 # t = √0.5 / 5
    at(rad, 5, 18)[0].should eq 0
  end

  it "places the viewBox by fit" do
    r = draw("fill=nonzero,fg:M0 0H10V10H0z", 20, 20, vb: "0,0,10,10", fit: "contain").not_nil!
    {r.x, r.y, r.w, r.h}.should eq({0, 0, 20, 20})
  end

  it "draws nothing for empty paths" do
    draw("fill=nonzero,fg:M0 0").should be_nil
  end
end
