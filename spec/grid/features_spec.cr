require "spec"
require "../../src/tesserula/grid"

private alias Grid = Tesserula::Grid

private alias GL = Tesserula::Render::GL

private RED  = Grid::Style.new(bg: "#ff2020")
private BLUE = Grid::Style.new(bg: "#2020ff")

# The {r, g, b} of pixel *x*, *y* of the top-down RGBA *px*, *width* wide.
private def at(px : Bytes, width : Int32, x : Int32, y : Int32) : {UInt8, UInt8, UInt8}
  i = (y * width + x) * 4
  {px[i], px[i + 1], px[i + 2]}
end

private def red?(c : {UInt8, UInt8, UInt8}) : Bool
  c[0] > 200 && c[2] < 80
end

private def blue?(c : {UInt8, UInt8, UInt8}) : Bool
  c[2] > 200 && c[0] < 80
end

private def dump(px : Bytes, w : Int32, h : Int32, name : String) : Nil
  return unless dir = ENV["TESSERULA_GRID_DUMP"]?
  File.open(File.join(dir, name), "w") do |f|
    f << "P6 " << w << ' ' << h << " 255\n"
    (w * h).times { |i| f.write(px[i * 4, 3]) }
  end
end

# Renders *surface* at *width* x *height* into a framebuffer and yields
# the embed, the framebuffer and a proc drawing a frame and reading it back.
private def render(surface : Grid::Surface, width : Int32, height : Int32, &)
  egl = Tesserula::Render::EGL.new
  egl.make_current
  embed = Grid::GLEmbed.new(surface, padding: 0)
  embed.resize(width, height)
  target = Tesserula::Render::GL::Framebuffer.new(width, height, Tesserula::Render::GL::NEAREST)
  frame = ->(age : Int32) do
    damage = embed.draw(target.id, age)
    {target.read_rgba, damage}
  end
  begin
    yield embed, frame, egl
  ensure
    target.delete
    embed.close
    egl.close
  end
end

describe "images" do
  it "rejects pixels of the wrong size" do
    expect_raises(ArgumentError) { Grid::Image.new(2, 2, Bytes.new(8)) }
  end

  it "draws an image into its cells beneath the text" do
    surface = Grid::Surface.new
    blue = Bytes.new(4 * 4 * 4) { |i| {0x20_u8, 0x20_u8, 0xff_u8, 0xff_u8}[i % 4] }
    image = Grid::Image.new(4, 4, blue)
    surface.root.draw { |p| p.image(2, 1, 4, 2, image, Grid::Fit::Stretch) }
    render(surface, 320, 160) do |embed, frame|
      cw = embed.cell_width
      ch = embed.cell_height
      px, _ = frame.call(0)
      dump(px, 320, 160, "image.ppm")
      blue?(at(px, 320, 4 * cw, 2 * ch)).should be_true
      blue?(at(px, 320, 1 * cw, 2 * ch)).should be_false
      blue?(at(px, 320, 4 * cw, 3 * ch + ch // 2)).should be_false

      surface.update { |s| s.root.paint(&.clear) }
      px, damage = frame.call(1)
      damage.should_not be_nil
      blue?(at(px, 320, 4 * cw, 2 * ch)).should be_false
    end
  end

  it "fits an image inside its cells" do
    surface = Grid::Surface.new(10, 4)
    image = Grid::Image.new(1, 1, Bytes[0, 0, 255, 255])
    surface.root.draw { |p| p.image(0, 0, 4, 2, image) }
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    v = screen.views[0]
    {v.dst_x, v.dst_y, v.dst_w, v.dst_h}.should eq({0, 0, 32, 32})
  end

  it "places an image on any pixel and stacks such images" do
    surface = Grid::Surface.new(10, 4)
    image = Grid::Image.new(1, 1, Bytes[0, 0, 255, 255])
    surface.root.draw do |p|
      p.image(0.5, 0.25, 2.0, 1.0, image, Grid::Fit::Stretch)
      p.image(1.0, 0.25, 2.0, 1.0, image, Grid::Fit::Stretch)
      p.image(1.0, 0.25, 2.0, 1.0, image, Grid::Fit::Stretch)
    end
    surface.root.canvas.pictures.size.should eq 2
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    v = screen.views[0]
    {v.dst_x, v.dst_y, v.dst_w, v.dst_h}.should eq({4, 4, 16, 16})
    {v.clip_x, v.clip_y, v.clip_w, v.clip_h}.should eq({4, 4, 16, 16})
  end

  it "letterboxes an image it contains and keeps the clip inside it" do
    surface = Grid::Surface.new(10, 4)
    image = Grid::Image.new(2, 1, Bytes.new(8, 255_u8))
    surface.root.draw { |p| p.image(0, 0, 4, 4, image) }
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    v = screen.views[0]
    {v.dst_x, v.dst_y, v.dst_w, v.dst_h}.should eq({0, 24, 32, 16})
    {v.clip_x, v.clip_y, v.clip_w, v.clip_h}.should eq({0, 24, 32, 16})
  end
end

# A *size* x *size* texture with the bytes *px*, exported. NVIDIA exports no
# one- or two-channel textures, so there an RGBA8 one holds the same bytes.
private def export_plane(egl, format, layout, size, px)
  id = 0_u32
  GL.gen_textures(1, pointerof(id))
  GL.bind_texture(GL::TEXTURE_2D, id)
  type = px.size // (size * size * (layout == GL::RG ? 2 : 1)) == 2 ? GL::UNSIGNED_SHORT : GL::UNSIGNED_BYTE
  GL.tex_image2d(GL::TEXTURE_2D, 0, format, size, size, 0, layout, type, px.to_unsafe.as(Void*))
  GL.finish
  image, buf = begin
    egl.export(id)
  rescue GfxUtil::EGL::Error
    GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, px.size // size // 4, size, 0, GL::RGBA, GL::UNSIGNED_BYTE, px.to_unsafe.as(Void*))
    GL.finish
    egl.export(id)
  end
  {id, image, buf}
end

describe Grid::Texture do
  it "writes parts, clipped, and counts versions" do
    tex = Grid::Texture.new(4, 2)
    tex.version.should eq 0
    tex.write(3, 1, 2, 1, Bytes[1, 2, 3, 4, 5, 6, 7, 8])
    tex.version.should eq 1
    tex.image.pixels[(1 * 4 + 3) * 4, 4].should eq Bytes[1, 2, 3, 4]
    tex.fill(-1, 0, 2, 1, 0xff0000ff_u32)
    tex.image.pixels[0, 8].should eq Bytes[255, 0, 0, 255, 0, 0, 0, 0]
    expect_raises(ArgumentError) { tex.write(Bytes.new(4)) }
    tex.update { |px| px[0] = 7_u8 }
    tex.image.pixels[0].should eq 7
    tex.version.should eq 3
  end

  it "redraws the changed pixels and wakes its surface" do
    surface = Grid::Surface.new
    tex = Grid::Texture.new(4, 4)
    tex.fill(0, 0, 4, 4, 0x2020ffff_u32)
    surface.root.draw { |p| p.image(2, 1, 4, 2, tex, Grid::Fit::Stretch) }
    render(surface, 320, 160) do |embed, frame|
      cw = embed.cell_width
      ch = embed.cell_height
      px, _ = frame.call(0)
      blue?(at(px, 320, 4 * cw, 2 * ch)).should be_true
      woke = false
      surface.waker = -> { woke = true; nil }
      tex.fill(0, 0, 4, 4, 0xff2020ff_u32)
      woke.should be_true
      px, damage = frame.call(1)
      damage.should_not be_nil
      red?(at(px, 320, 4 * cw, 2 * ch)).should be_true
    end
  end

  # Red in BT.709 limited range: 8-bit samples, or 10-bit ones in the high
  # bits of 16.
  {
    "NV12" => { {GL::R8, GL::RED, 8, Bytes.new(64, 63_u8)},
               {GL::RG8, GL::RG, 4, Bytes.new(32) { |i| i.even? ? 102_u8 : 240_u8 }} },
    "P010" => { {GL::R16, GL::RED, 8, Bytes.new(128) { |i| i.even? ? 0_u8 : 63_u8 }},
               {GL::RG16, GL::RG, 4, Bytes.new(64) { |i| {0_u8, 102_u8, 0_u8, 240_u8}[i % 4] }} },
  }.each do |fourcc, data|
    it "converts a #{fourcc} dma-buf to RGB" do
      surface = Grid::Surface.new
      render(surface, 320, 160) do |embed, frame, egl|
        planes = data.map { |(format, layout, size, px)| export_plane(egl, format, layout, size, px) }
        bufs = planes.map(&.[2])
        dmabuf = Grid::Dmabuf.new(Grid::Dmabuf.fourcc(fourcc),
          bufs.map { |b| Grid::Dmabuf::Plane.new(b.planes[0].fd, b.planes[0].offset, b.planes[0].stride) }.to_a,
          bufs[0].modifier, Grid::Dmabuf::Matrix::BT709)
        tex = Grid::Texture.new(8, 8, dmabuf)
        planes.each do |(id, image, buf)|
          buf.close
          egl.destroy(image)
          GL.delete_textures(1, pointerof(id))
        end
        surface.root.draw { |p| p.image(2, 1, 4, 2, tex, Grid::Fit::Stretch) }
        shot, _ = frame.call(0)
        tex.error.should be_nil
        red?(at(shot, 320, 4 * embed.cell_width, 2 * embed.cell_height)).should be_true
      end
    end
  end

  it "shows an imported dma-buf and parts of it" do
    surface = Grid::Surface.new
    render(surface, 320, 160) do |embed, frame, egl|
      src = 0_u32
      GL.gen_textures(1, pointerof(src))
      GL.bind_texture(GL::TEXTURE_2D, src)
      px = Bytes.new(4 * 4 * 4) { |i| {0x20_u8, 0x20_u8, 0xff_u8, 0xff_u8}[i % 4] }
      GL.tex_image2d(GL::TEXTURE_2D, 0, GL::RGBA8, 4, 4, 0, GL::RGBA, GL::UNSIGNED_BYTE, px.to_unsafe.as(Void*))
      GL.finish
      image, buf = egl.export(src)
      dmabuf = Grid::Dmabuf.new(buf.fourcc, buf.planes.map { |p| Grid::Dmabuf::Plane.new(p.fd, p.offset, p.stride) }, buf.modifier)
      tex = Grid::Texture.new(4, 4, dmabuf)
      buf.close
      egl.destroy(image)
      GL.delete_textures(1, pointerof(src))
      tex.imported?.should be_true
      surface.root.draw do |p|
        p.image(2, 1, 4, 2, tex, Grid::Fit::Stretch)
        p.image(8, 1, 4, 2, tex, Grid::Fit::Cover)
      end
      cw = embed.cell_width
      ch = embed.cell_height
      shot, _ = frame.call(0)
      tex.error.should be_nil
      blue?(at(shot, 320, 4 * cw, 2 * ch)).should be_true
      blue?(at(shot, 320, 10 * cw, 2 * ch)).should be_true
      tex.fill(0, 0, 4, 4, 0xff2020ff_u32)
      tex.imported?.should be_false
      shot, _ = frame.call(1)
      red?(at(shot, 320, 4 * cw, 2 * ch)).should be_true
      red?(at(shot, 320, 10 * cw, 2 * ch)).should be_true
    end
  end

  it "makes fourcc codes" do
    Grid::Dmabuf.fourcc("AR24").should eq 0x34325241_u32
    expect_raises(ArgumentError) { Grid::Dmabuf.fourcc("AR2") }
  end
end

describe "frame callbacks" do
  it "runs on every frame with its time until cancelled" do
    surface = Grid::Surface.new(10, 4)
    times = [] of Float64
    clip = surface.on_frame { |now| times << now }
    surface.dirty?.should be_true
    surface.begin_frame(100.0)
    surface.end_frame
    surface.dirty?.should be_true
    surface.begin_frame(116.0)
    times.should eq [100.0, 116.0]
    clip.cancel
    surface.end_frame
    surface.dirty?.should be_false
    surface.begin_frame(132.0)
    times.size.should eq 2
  end
end

describe Grid::Layer do
  it "floats over the grid and leaves no trace when hidden" do
    surface = Grid::Surface.new
    pop = surface.layer("pop", 4, 1, 8, 2, background: RED, radius: 3, shadow: 6, border: "#ffffff")
    pop.draw { |p| p.text(1, 0, "menu", RED.with(fg: "#ffffff")) }
    render(surface, 320, 160) do |embed, frame|
      cw = embed.cell_width
      ch = embed.cell_height
      px, _ = frame.call(0)
      dump(px, 320, 160, "layer.ppm")
      red?(at(px, 320, 8 * cw, 2 * ch + ch // 2)).should be_true
      red?(at(px, 320, 2 * cw, 2 * ch)).should be_false

      pop.visible = false
      px, damage = frame.call(1)
      damage = damage.should_not be_nil
      damage.should_not be_empty
      red?(at(px, 320, 8 * cw, 2 * ch + ch // 2)).should be_false
    end
  end

  it "takes the pointer over the regions beneath it" do
    surface = Grid::Surface.new(20, 6)
    below = surface.root.add("below", 0, 0, 20, 6, focusable: true)
    pop = surface.layer("pop", 2, 2, 6, 2, focusable: true)
    item = pop.add("item", 1, 1, 3, 1)
    surface.region_at(3, 3).should be item
    surface.region_at(3, 2).should be pop
    surface.region_at(10, 3).should be below
    clicks = [] of {Int32, Int32}
    item.on(Grid::Event::Press) { |e| clicks << {e.x, e.y} }
    surface.press(4, 3, 0.5, 0.5, 1, Tesserula::Mods::None)
    clicks.should eq [{1, 0}]
    surface.focused.should be pop
  end

  it "raises over other layers" do
    surface = Grid::Surface.new(20, 6)
    a = surface.layer("a", 0, 0, 5, 5)
    b = surface.layer("b", 2, 2, 5, 5)
    surface.region_at(3, 3).should be b
    a.raise_to_top
    surface.layers.should eq [b, a]
    surface.region_at(3, 3).should be a
  end
end

describe "smooth scrolling" do
  it "draws a region scrolled by part of a row" do
    surface = Grid::Surface.new(10, 4)
    list = surface.root.add("list", 0, 0, 10, 4)
    list.content_size = {10, 10}
    list.draw { |p| 10.times { |i| p.text(0, i, "row#{i}") } }
    list.scroll_to(0, 1.5)
    list.scroll_y.should eq 1
    list.lift.should eq 0.5
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    screen.slides.size.should eq 1
    s = screen.slides[0]
    s.dy.should eq -8
    String.build { |io| 4.times { |x| io << s.edge[0][x].rune.chr } }.should eq "row5"
  end

  it "draws the shifts a canvas declares" do
    surface = Grid::Surface.new(10, 4)
    view = surface.root.add("view", 0, 0, 10, 4)
    view.draw { |p| 4.times { |i| p.text(0, i, "row#{i}") } }
    edge = Array.new(10) { |x| Grid::Cell.new(x < 4 ? "top!"[x].ord.to_u32 : ' '.ord.to_u32) }
    view.canvas.shifts << Grid::Shift.new(0, 1, 10, 3, 0, 5, edge)
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    screen.slides.size.should eq 1
    s = screen.slides[0]
    {s.x0, s.y0, s.x1, s.y1, s.dx, s.dy}.should eq({0, 1, 10, 4, 0, 5})
    String.build { |io| 4.times { |x| io << s.edge[0][x].rune.chr } }.should eq "top!"
  end

  it "draws a column edge for sideways shifts" do
    surface = Grid::Surface.new(6, 2)
    view = surface.root.add("view", 0, 0, 6, 2)
    edge = [Grid::Cell.new('a'.ord.to_u32), Grid::Cell.new('b'.ord.to_u32)]
    view.canvas.shifts << Grid::Shift.new(1, 0, 4, 2, -3, 0, edge)
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    s = screen.slides[0]
    {s.dx, s.dy}.should eq({-3, 0})
    s.edge.size.should eq 2
    s.edge[0][4].rune.chr.should eq 'a'
    s.edge[1][4].rune.chr.should eq 'b'
  end

  it "snaps to whole rows under a region that covers it" do
    surface = Grid::Surface.new(10, 4)
    list = surface.root.add("list", 0, 0, 10, 4)
    list.content_size = {10, 10}
    surface.root.add("over", 0, 0, 2, 1)
    list.scroll_to(0, 1.5)
    screen = Grid::Screen.new
    screen.compose(surface, surface.root, 8, 16)
    screen.slides.should be_empty
    list.shown_lift.should eq 0.0
  end

  it "glides to the target over a few frames" do
    surface = Grid::Surface.new(10, 4)
    list = surface.root.add("list", 0, 0, 10, 4)
    list.content_size = {10, 20}
    list.scroll_to(0, 6, smooth: true)
    list.scrolling?.should be_true
    surface.dirty?.should be_true
    t = Tesserula.now_ms
    surface.begin_frame(t)
    surface.begin_frame(t + 50)
    list.scroll_top.should be > 0.0
    list.scroll_top.should be < 6.0
    surface.begin_frame(t + 400)
    list.scroll_top.should eq 6.0
    list.scrolling?.should be_false
  end

  it "shows the rows between whole rows in pixels" do
    surface = Grid::Surface.new
    list = surface.root.add("list", 0, 0, 10, 4)
    list.content_size = {10, 10}
    list.draw { |p| 10.times { |i| p.fill(0, i, 10, 1, style: i.even? ? RED : BLUE) } }
    render(surface, 320, 160) do |embed, frame|
      ch = embed.cell_height
      px, _ = frame.call(0)
      blue?(at(px, 320, 4, ch * 3 // 4)).should be_false
      list.scroll_to(0, 0.5)
      px, _ = frame.call(1)
      dump(px, 320, 160, "scroll.ppm")
      red?(at(px, 320, 4, ch // 4)).should be_true
      blue?(at(px, 320, 4, ch * 3 // 4)).should be_true
      red?(at(px, 320, 4, ch * 3 + ch * 3 // 4)).should be_true
      list.scroll_to(0, 1)
      px, _ = frame.call(1)
      blue?(at(px, 320, 4, ch // 4)).should be_true
    end
  end
end

describe Grid::GpuImage do
  it "shows what its block draws, the right way up, and draws again on request" do
    surface = Grid::Surface.new
    calls = 0
    all_blue = false
    scene = Grid::GpuImage.new(8, 8) do |t|
      calls += 1
      t.width.should eq 8
      Tesserula::Render::GL.enable(Tesserula::Render::GL::SCISSOR_TEST)
      Tesserula::Render::GL.scissor(0, t.height // 2, t.width, t.height // 2)
      all_blue ? Tesserula::Render::GL.clear_color(0.1, 0.1, 1.0, 1.0) : Tesserula::Render::GL.clear_color(1.0, 0.1, 0.1, 1.0)
      Tesserula::Render::GL.clear(Tesserula::Render::GL::COLOR_BUFFER_BIT)
      Tesserula::Render::GL.scissor(0, 0, t.width, t.height // 2)
      Tesserula::Render::GL.clear_color(0.1, 0.1, 1.0, 1.0)
      Tesserula::Render::GL.clear(Tesserula::Render::GL::COLOR_BUFFER_BIT)
    end
    surface.root.draw { |p| p.image(2, 1, 4, 2, scene, Grid::Fit::Stretch) }
    render(surface, 320, 160) do |embed, frame|
      cw = embed.cell_width
      ch = embed.cell_height
      px, _ = frame.call(0)
      red?(at(px, 320, 4 * cw, 1 * ch + ch // 2)).should be_true
      blue?(at(px, 320, 4 * cw, 2 * ch + ch // 2)).should be_true
      calls.should eq 1
      frame.call(1)
      calls.should eq 1

      woke = false
      surface.waker = -> { woke = true; nil }
      all_blue = true
      scene.repaint
      woke.should be_true
      px, damage = frame.call(1)
      damage.should_not be_nil
      calls.should eq 2
      blue?(at(px, 320, 4 * cw, 1 * ch + ch // 2)).should be_true
    end
  end

  it "keeps the block's error and its last picture" do
    surface = Grid::Surface.new
    fail = false
    scene = Grid::GpuImage.new(4, 4) do
      raise "boom" if fail
      Tesserula::Render::GL.clear_color(1.0, 0.1, 0.1, 1.0)
      Tesserula::Render::GL.clear(Tesserula::Render::GL::COLOR_BUFFER_BIT)
    end
    surface.root.draw { |p| p.image(2, 1, 4, 2, scene, Grid::Fit::Stretch) }
    render(surface, 320, 160) do |embed, frame|
      frame.call(0)
      fail = true
      scene.resize(6, 6)
      scene.width.should eq 6
      frame.call(1)
      scene.error.should eq "boom"
      expect_raises(ArgumentError) { scene.resize(0, 4) }
    end
  end
end
