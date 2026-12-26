require "spec"
require "../../src/tesserula/grid"

private alias Grid = Tesserula::Grid

private def lit(px : Bytes, width : Int32, x0 : Int32, y0 : Int32, x1 : Int32, y1 : Int32, channel : Int32) : Int32
  n = 0
  (y0...y1).each { |y| (x0...x1).each { |x| n += 1 if px[(y * width + x) * 4 + channel] > 160 } }
  n
end

private def dump(px : Bytes, w : Int32, h : Int32, name : String) : Nil
  return unless dir = ENV["TESSERULA_GRID_DUMP"]?
  File.open(File.join(dir, name), "w") do |f|
    f << "P6 " << w << ' ' << h << " 255\n"
    (w * h).times { |i| f.write(px[i * 4, 3]) }
  end
end

describe Grid::BufferEmbed do
  it "makes lines taller or shorter by the font's line height" do
    w, h = Grid::Embed.cell_size(Grid::Font.new("monospace", 12.0))
    Grid::Embed.cell_size(Grid::Font.new("monospace", 12.0, line_height: 1.5)).should eq({w, (h * 1.5).round.to_i})
    Grid::Embed.cell_size(Grid::Font.new("monospace", 12.0, line_height: 0.8)).should eq({w, (h * 0.8).round.to_i})
  end

  it "draws frames into dma-bufs, top row first, with damage" do
    surface = Grid::Surface.new
    red = Grid::Style.new(fg: "#ff2020")
    surface.root.draw { |p| p.text(0, 0, "Grid ███", red) }
    embed = Grid::BufferEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
    frames = [] of Grid::BufferEmbed::Frame
    embed.on_frame { |f| frames << f }
    embed.resize(320, 120)
    embed.update
    frames.size.should eq 1
    f = frames[0]
    f.width.should eq 320
    f.planes.size.should be >= 1
    f.planes[0].fd.should be >= 0
    px = embed.pixels(f)
    dump(px, f.width, f.height, "buffer.ppm")
    ch = embed.cell_height
    lit(px, f.width, 0, 0, f.width, ch, 0).should be > 20
    lit(px, f.width, 0, f.height - ch, f.width, f.height, 0).should eq 0

    embed.update
    frames.size.should eq 1

    surface.update { |s| s.root.paint { |p| p.text(0, 2, "x") } }
    embed.update
    frames.size.should eq 2
    frames[1].buffer.should_not be f.buffer
    frames[1].damage.should be_nil

    embed.recycle(frames[0])
    surface.update { |s| s.root.paint { |p| p.text(0, 3, "y") } }
    embed.update
    frames.size.should eq 3
    frames[2].buffer.should be f.buffer
    damage = frames[2].damage.should_not be_nil
    damage.should_not be_empty
    damage.all? { |r| r.y >= 2 * ch - 4 }.should be_true
    embed.close
  end

  it "reads a translucent background as straight alpha" do
    surface = Grid::Surface.new(theme: Grid::Theme.new(background: "#f6f6f9", opacity: 0.5))
    embed = Grid::BufferEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
    frames = [] of Grid::BufferEmbed::Frame
    embed.on_frame { |f| frames << f }
    embed.resize(64, 48)
    embed.update
    px = embed.pixels(frames[0])
    i = (40 * 64 + 32) * 4
    # premultiplied, the color would be about half: 123
    px[i].to_i.should be_close(0xf6, 2)
    px[i + 2].to_i.should be_close(0xf9, 2)
    px[i + 3].to_i.should be_close(128, 1)
  end

  it "draws everything again after a redraw" do
    surface = Grid::Surface.new
    surface.root.draw { |p| p.text(0, 0, "Grid") }
    embed = Grid::BufferEmbed.new(surface, buffers: 2)
    frames = [] of Grid::BufferEmbed::Frame
    embed.on_frame { |f| frames << f }
    embed.resize(100, 50)
    embed.update
    first = embed.pixels(frames[0])
    embed.recycle(frames[0])
    embed.update
    frames.size.should eq 1

    embed.redraw
    embed.update
    frames.size.should eq 2
    frames[1].damage.should be_nil
    embed.pixels(frames[1]).should eq first

    embed.update
    frames.size.should eq 2
    embed.close
  end

  it "waits for a buffer when all are held" do
    surface = Grid::Surface.new
    embed = Grid::BufferEmbed.new(surface, buffers: 2)
    frames = [] of Grid::BufferEmbed::Frame
    embed.on_frame { |f| frames << f }
    wakes = 0
    embed.on_wake { wakes += 1 }
    embed.resize(100, 50)
    3.times do |i|
      surface.update { |s| s.root.paint { |p| p.text(0, 0, i.to_s) } }
      embed.update
    end
    frames.size.should eq 2
    embed.recycle(frames[0])
    wakes.should be > 0
    embed.update
    frames.size.should eq 3
    embed.close
  end
end

describe Grid::GLEmbed do
  it "draws into the host's framebuffer" do
    egl = Tesserula::Render::EGL.new
    egl.make_current
    surface = Grid::Surface.new
    surface.root.draw { |p| p.big(0, 0, 8, 2, "AB", style: Grid::Style.new(fg: "#30ff30")) }
    embed = Grid::GLEmbed.new(surface, padding: 0)
    embed.resize(200, 100)
    target = Tesserula::Render::GL::Framebuffer.new(200, 100, Tesserula::Render::GL::NEAREST)
    embed.draw(target.id).should be_nil
    px = target.read_rgba
    dump(px, 200, 100, "gl.ppm")
    lit(px, 200, 0, 0, 200, 2 * embed.cell_height, 1).should be > 30
    embed.draw(target.id, 1).should eq [] of Grid::Rect
    target.delete
    embed.close
    egl.close
  end
end

describe "Grid::BufferEmbed layers shown apart" do
  it "draws a popup layer into a frame of its own, out of the window's" do
    surface = Grid::Surface.new
    red = Grid::Style.new(fg: "#ff2020")
    menu = surface.layer("menu", 2, 1, 6, 2)
    menu.draw { |p| p.text(0, 0, "██████", red) }
    menu.detach = Grid::Detach::Popup
    menu.anchor = {2, 0, 4, 1}
    embed = Grid::BufferEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
    frames = [] of Grid::BufferEmbed::Frame
    lists = [] of Array(Grid::BufferEmbed::Apart)
    embed.on_frame { |f| frames << f }
    embed.on_apart { |l| lists << l }
    embed.resize(320, 120)
    cw, ch = embed.cell_width, embed.cell_height

    # Hosts that show nothing apart keep the layer in the window.
    embed.update
    lists.should be_empty
    menu.apart.should eq Grid::Detach::None
    frames.each { |f| embed.recycle(f) }
    frames.clear

    surface.update { |s| s.detachable = Grid::Detach::Popup | Grid::Detach::Subsurface }
    embed.update
    lists.size.should eq 1
    a = lists[0][0]
    a.layer.should be menu
    a.detach.should eq Grid::Detach::Popup
    {a.place.x, a.place.y, a.place.width, a.place.height}.should eq({2 * cw, ch, 6 * cw, 2 * ch})
    anchor = a.anchor.should_not be_nil
    {anchor.x, anchor.y, anchor.width, anchor.height}.should eq({2 * cw, 0, 4 * cw, ch})
    menu.apart.should eq Grid::Detach::Popup

    main = frames.find(&.layer.nil?).should_not be_nil
    px = embed.pixels(main)
    lit(px, main.width, 2 * cw, ch, 8 * cw, 3 * ch, 0).should eq 0
    own = frames.find(&.layer.same?(menu)).should_not be_nil
    {own.width, own.height}.should eq({6 * cw, 2 * ch})
    lit(embed.pixels(own), own.width, 0, 0, own.width, ch, 0).should be > 20

    # The window's input passes popups by; the popup's reaches only it.
    surface.region_at(3, 1).should_not be menu
    surface.within = menu
    surface.region_at(3, 1).should be menu
    surface.region_at(0, 0).should be_nil
    surface.within = nil
    frames.each { |f| embed.recycle(f) }
    frames.clear

    # A layer no longer shown apart leaves the list.
    surface.update { menu.detach = Grid::Detach::None }
    embed.update
    lists.last.should be_empty
    menu.apart.should eq Grid::Detach::None
    embed.close
  end

  it "keeps a subsurface layer in the window while a window layer covers it" do
    surface = Grid::Surface.new
    surface.detachable = Grid::Detach::Popup | Grid::Detach::Subsurface
    video = surface.layer("video", 0, 0, 10, 4)
    video.draw { |p| p.text(0, 0, "video") }
    video.detach = Grid::Detach::Subsurface
    over = surface.layer("over", 5, 2, 4, 2)
    over.draw { |p| p.text(0, 0, "tip") }
    embed = Grid::BufferEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
    frames = [] of Grid::BufferEmbed::Frame
    embed.on_frame { |f| frames << f }
    embed.resize(320, 120)
    embed.update
    video.apart.should eq Grid::Detach::None
    frames.each { |f| embed.recycle(f) }

    surface.update { over.visible = false }
    embed.update
    video.apart.should eq Grid::Detach::Subsurface
    embed.close
  end
end
