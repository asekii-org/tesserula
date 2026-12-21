require "spec"
require "../../src/tesserula/render"

private alias Render = Tesserula::Render

private def library : Render::LibFT::Library*
  lib_ptr = Pointer(Render::LibFT::Library).null
  Render::LibFT.FT_Init_FreeType(pointerof(lib_ptr)).should eq 0
  lib_ptr
end

describe "rendering" do
  it "draws a row of text into a framebuffer" do
    egl = Render::EGL.new
    egl.make_current
    Render::GL.load { |name| Render::LibEGL.eglGetProcAddress(name) } unless Render::GL.loaded?
    shared = Render::Shared.new
    fonts = Render::Font::Cache.acquire(library, Render::Font::Options.new("monospace", 16.0), 0.0, 1.0)
    cache = shared.cache(fonts, 0)
    scene = Render::Scene.new
    scene.cw = fonts.metrics.cell_width
    scene.ch = fonts.metrics.cell_height
    cols, rows = 10, 2
    w, h = cols * scene.cw, rows * scene.ch
    gpu = Render::GPU.new(shared)
    gpu.resize(w, h)
    scene.damage.resize(w, h)
    scene.resize(cols, rows, {0, 0})
    builder = Render::RowBuilder.new(fonts, cache, scene)
    builder.resize(cols)
    red = 0xff0000ff_u32
    line = Slice(Render::Ink).new(cols) { |i| Render::Ink.new(rune: "Hi ═▓ abcd"[i].ord.to_u32, fg: 0xffffffff_u32, bg: i < 2 ? red : 0_u32) }
    builder.build_row(0, line, [] of Render::Block)
    builder.build_row(1, Slice(Render::Ink).new(cols) { Render::Ink.new }, [Render::Block.new(0, 0, 4, 2, "Big", 2.0)])
    target = Render::GL::Framebuffer.new(w, h, Render::GL::NEAREST)
    gpu.target = target.id
    frame = scene.damage.finish
    gpu.render(scene, [] of Render::ImageView, cache, [] of Render::Fill, {0xff201010_u32, 1.0}, false, frame || [scene.damage.bounds],
      [scene.damage.bounds], false, false)
    px = target.read_rgba
    px.size.should eq w * h * 4
    if dump = ENV["TESSERULA_RENDER_DUMP"]?
      File.open(dump, "w") do |f|
        f << "P6 " << w << ' ' << h << " 255\n"
        h.times { |yy| w.times { |xx| i = (yy * w + xx) * 4; f.write(px[i, 3]) } }
      end
    end
    lit = 0
    (w * h).times { |i| lit += 1 if px[i * 4 + 1] > 128 }
    lit.should be > 10

    # A piece of a block draws only its cells.
    blank = Slice(Render::Ink).new(cols) { Render::Ink.new }
    piece = Render::Block.new(0, 0, 4, 2, "WW", 2.0, fg: 0xffffffff_u32, part: {0, 0, 2, 2})
    builder.build_row(0, blank, [piece])
    builder.build_row(1, blank, [piece])
    frame = scene.damage.finish
    gpu.render(scene, [] of Render::ImageView, cache, [] of Render::Fill, {0xff201010_u32, 1.0}, false, frame || [scene.damage.bounds],
      [scene.damage.bounds], false, false)
    px = target.read_rgba
    inside = outside = 0
    h.times do |yy|
      w.times do |xx|
        next unless px[(yy * w + xx) * 4 + 1] > 128
        xx < 2 * scene.cw ? (inside += 1) : (outside += 1)
      end
    end
    inside.should be > 10
    outside.should eq 0
    builder.close
    gpu.close
    shared.release(cache)
    shared.close
    egl.close
  end
end
