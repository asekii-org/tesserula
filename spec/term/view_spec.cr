require "spec"
require "../../src/tesserula"

private alias Terminal = Tesserula::Terminal
private alias Grid = Tesserula::Grid

# A terminal drawn into buffers, read back pixel by pixel.
private class Shown
  getter surface = Grid::Surface.new(theme: Grid::Theme.new(foreground: "#ffffff", background: "#000000", cursor: "#808080"))
  getter view : Terminal::View
  getter embed : Grid::BufferEmbed
  @last : Grid::BufferEmbed::Frame? = nil
  @pixels = Bytes.empty
  @width = 0

  def initialize(cols : Int32, rows : Int32)
    @embed = Grid::BufferEmbed.new(@surface, Grid::Font.new("monospace", 12.0), padding: 0)
    @embed.on_frame { |f| @last = f }
    @view = Terminal::View.new(@surface.root)
    @embed.resize(cols * @embed.cell_width, rows * @embed.cell_height)
    show
  end

  def term : Terminal
    @view.terminal
  end

  # Draws what changed.
  def show : Nil
    @embed.update
    return unless frame = @last
    @pixels = @embed.pixels(frame)
    @width = frame.width
    @embed.recycle(frame)
    @last = nil
  end

  # The color in the middle of cell *x*, *y*, moved *dx*, *dy* cells.
  def color(x : Int32, y : Int32, dx : Float64 = 0.5, dy : Float64 = 0.5) : {UInt8, UInt8, UInt8}
    px = ((x + dx) * @embed.cell_width).to_i
    py = ((y + dy) * @embed.cell_height).to_i
    i = (py * @width + px) * 4
    {@pixels[i], @pixels[i + 1], @pixels[i + 2]}
  end
end

private RED   = {255_u8, 0_u8, 0_u8}
private GREEN = {0_u8, 255_u8, 0_u8}
private BLUE  = {0_u8, 0_u8, 255_u8}
private WHITE = {255_u8, 255_u8, 255_u8}
private BLACK = {0_u8, 0_u8, 0_u8}

private def solid(color : {UInt8, UInt8, UInt8}, width = 8, height = 8) : Terminal::Image
  pixels = Bytes.new(width * height * 4, 255_u8)
  (width * height).times { |i| 3.times { |k| pixels[i * 4 + k] = color[k] } }
  Terminal::Image.new(width, height, pixels)
end

private def frame(surface : Grid::Surface, now : Float64 = Tesserula.now_ms) : Nil
  surface.run_timers(now)
  surface.begin_frame
  surface.end_frame
end

# A user of a terminal on a surface: what it copies and what reaches the app.
private class Hand
  getter surface : Grid::Surface
  getter view : Terminal::View
  getter heard = [] of String
  getter copied = [] of String
  getter typed = [] of String
  getter keys = [] of Tesserula::KeyEvent

  def initialize(cols : Int32, rows : Int32)
    @surface = Grid::Surface.new(cols, rows)
    # The app listens before the view is there.
    @surface.root.on(Grid::Event::Text) { |ev| @typed << ev.text }
    @surface.root.on(Grid::Event::Input) { |ev| @keys << ev.key unless ev.key.text_input }
    @view = Terminal::View.new(@surface.root)
    @view.on_selection { |text| @heard << text }
    @surface.copier = ->(text : String) { @copied << text; nil }
    @surface.focus(@surface.root)
  end

  def term : Terminal
    @view.terminal
  end

  def draw : Nil
    frame(@surface)
  end

  def press(x : Int32, y : Int32, mods = Tesserula::Mods::None) : Nil
    @surface.press(x, y, 0.5, 0.5, 1, mods)
  end

  def release(x : Int32, y : Int32, mods = Tesserula::Mods::None) : Nil
    @surface.release(x, y, 0.5, 0.5, 1, mods)
  end

  def drag(from : {Int32, Int32}, to : {Int32, Int32}, mods = Tesserula::Mods::None) : Nil
    press(*from, mods)
    @surface.motion(*to, 0.5, 0.5, mods)
    release(*to, mods)
  end

  def type(text : String) : Nil
    text.each_char { |c| @surface.key(Tesserula::KeyEvent.new(code: c.ord.to_u32, text: c.to_s)) }
  end

  def key(key : Tesserula::Key) : Nil
    @surface.key(Tesserula::KeyEvent.new(key))
  end

  def prompt : String
    canvas = @surface["#{@surface.root.name}.search"].canvas
    canvas.cells.join(&.rune.unsafe_chr).rstrip
  end
end

private def line(surface : Grid::Surface, y : Int32) : String
  canvas = surface.root.canvas
  (0...canvas.cols).join { |x| canvas.cells[y * canvas.cols + x].rune.unsafe_chr }.rstrip
end

describe Terminal::View do
  it "takes the region's size and shows the text and the cursor" do
    surface = Grid::Surface.new(20, 4)
    view = Terminal::View.new(surface.root)
    view.terminal.size.should eq({20, 4})
    view.terminal.write("one\ntwo")
    frame(surface)
    line(surface, 1).should eq "two"
    surface.root.cursor.should eq Grid::Cursor.new(3, 1)
    surface.resize(10, 3)
    view.terminal.size.should eq({10, 3})
    frame(surface)
    line(surface, 0).should eq "one"
  end

  it "holds back an update until it ends" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    view.terminal.update do |term|
      term.write("half")
      frame(surface)
      line(surface, 0).should eq ""
    end
    surface.dirty?.should be_true
    frame(surface)
    line(surface, 0).should eq "half"
  end

  it "opens a link a program asks for as a click on it" do
    view = Terminal::View.new(Grid::Surface.new(10, 2).root)
    view.open_link("https://example.org").should be_false
    opened = [] of String
    view.on_link { |link| opened << link.uri }
    view.open_link("https://example.org").should be_true
    opened.should eq ["https://example.org"]
  end

  it "opens hyperlinks and scrolls the history" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    opened = [] of String
    view.on_link { |link| opened << link.uri }
    view.terminal.link("https://example.org", &.write("ab"))
    frame(surface)
    view.link_at(1, 0).try(&.uri).should eq "https://example.org"
    view.link_at(2, 0).should be_nil
    surface.root.surface.deliver(Grid::Event::Click.new(surface.root, 0, 0, 0.5, 0.5, Tesserula::Mods::None, 1_u32, 1, 1))
    opened.should eq ["https://example.org"]
    view.terminal.write("\n\n\n\n")
    surface.deliver(Grid::Event::Scroll.new(surface.root, 0, 0, 0.5, 0.5, Tesserula::Mods::None, 0_u32, 0.0, -3.0))
    view.terminal.view_offset.should eq 3
  end

  it "opens plain URLs clicked with Ctrl" do
    surface = Grid::Surface.new(20, 4)
    view = Terminal::View.new(surface.root)
    opened = [] of String
    view.on_link { |link| opened << link.uri }
    view.terminal.write("see https://example.org/a_(b).\ngo www.ex.com/x")
    frame(surface)
    click = ->(x : Int32, y : Int32, mods : Tesserula::Mods) do
      surface.deliver(Grid::Event::Click.new(surface.root, x, y, 0.5, 0.5, mods, 0_u32, 1, 1))
    end
    click.call(10, 0, Tesserula::Mods::None)
    opened.should be_empty
    view.url_at(8, 1).should eq "https://example.org/a_(b)"
    view.url_at(9, 1).should be_nil
    click.call(10, 0, Tesserula::Mods::Control)
    click.call(3, 1, Tesserula::Mods::Control)
    click.call(5, 2, Tesserula::Mods::Control)
    opened.should eq ["https://example.org/a_(b)", "https://example.org/a_(b)", "https://www.ex.com/x"]
  end

  it "draws the badge over the top right, its variables filled in" do
    surface = Grid::Surface.new(20, 10)
    view = Terminal::View.new(surface.root)
    badge = -> { surface.root.canvas.blocks.find(&.text.starts_with?("on")) }
    view.terminal.set_user_var("branch", "main")
    view.terminal.badge = "on \\(user.branch)"
    frame(surface)
    b = badge.call.not_nil!
    {b.text, b.x, b.y, b.cols, b.rows}.should eq({"on main", 10, 0, 10, 2})
    view.terminal.set_user_var("branch", "dev")
    view.terminal.write("x\n" * 12)
    frame(surface)
    badge.call.not_nil!.text.should eq "on dev"
    surface.root.canvas.blocks.size.should eq 1
    view.terminal.badge = ""
    frame(surface)
    badge.call.should be_nil
  end

  it "draws the reported progress along the top" do
    surface = Grid::Surface.new(20, 4)
    view = Terminal::View.new(surface.root)
    bar = -> { surface.root.canvas.pictures.map { |p| {p.cols, p.area[2]} } }
    view.terminal.report_status(:working, progress: 40)
    frame(surface)
    bar.call.should eq [{8, 8.0}]
    view.terminal.report_status(:working, id: "sub", progress: 90)
    view.terminal.report_status(:error)
    frame(surface)
    bar.call.should eq [{20, 20.0}]
    view.terminal.report_status(:done)
    frame(surface)
    bar.call.should be_empty
  end

  it "labels links, URLs, paths and hashes to open or copy" do
    hand = Hand.new(40, 5)
    opened = [] of String
    hand.view.on_link { |link| opened << link.uri }
    hand.term.link("https://ex.org/d", &.write("docs"))
    hand.term.write(" see /etc/hosts\nurl https://example.org/a.\ncommit 1a2b3c4d src/a.cr:12 10.0.0.1:80")
    hand.draw
    hand.surface.key(Tesserula::KeyEvent.new(code: 'e'.ord.to_u32, mods: Tesserula::Mods::Control | Tesserula::Mods::Shift))
    hand.view.hinting?.should be_true
    hand.view.hints.map { |h| {h.label, h.text, h.x, h.y} }.should eq [
      {"a", "1a2b3c4d", 7, 2}, {"s", "src/a.cr:12", 16, 2}, {"d", "10.0.0.1:80", 28, 2},
      {"f", "https://example.org/a", 4, 1}, {"g", "https://ex.org/d", 0, 0}, {"h", "/etc/hosts", 9, 0},
    ]
    hand.draw
    canvas = hand.surface.root.canvas
    canvas.cells[2 * 40 + 7].rune.should eq 'a'.ord
    hand.type("f")
    hand.view.hinting?.should be_false
    opened.should eq ["https://example.org/a"]
    hand.draw
    canvas.cells[2 * 40 + 7].rune.should eq '1'.ord
    hand.view.start_hints
    hand.type("G")
    hand.view.start_hints
    hand.type("xh")
    hand.copied.should eq ["https://ex.org/d", "/etc/hosts"]
    hand.view.start_hints
    hand.key(:escape)
    hand.view.hinting?.should be_false
    hand.typed.should be_empty
  end

  it "tints the background of remote and elevated output" do
    shown = Shown.new(10, 6)
    t = shown.term
    t.write("local\n")
    t.start_context(:remote, hostname: "far")
    t.write("far\n")
    t.start_context(:elevate, user: "root")
    t.write("root\n")
    t.end_context
    t.write("far\n")
    t.end_context
    t.write("local")
    shown.show
    black = {0_u8, 0_u8, 0_u8}
    colors = (0..4).map { |y| shown.color(8, y) }
    colors[0].should eq black
    colors[4].should eq black
    colors[1].should_not eq black
    colors[3].should eq colors[1]
    colors[2].should_not eq colors[1]
    colors[2].should_not eq black
    colors[2][0].should be > colors[2][2]
  end

  it "keeps search matches visible in tinted rows" do
    surface = Grid::Surface.new(20, 4)
    view = Terminal::View.new(surface.root)
    view.terminal.start_context(:remote)
    view.terminal.write("find me")
    view.terminal.search("me")
    frame(surface)
    bg = ->(x : Int32) { surface.styles[surface.root.canvas.cells[x].style].bg }
    bg.call(5).should_not eq bg.call(2)
    bg.call(5).should eq Tesserula::Color.index(208)
  end

  it "paints the badge" do
    shown = Shown.new(20, 10)
    lit = -> { (10...20).sum { |x| (0...2).count { |y| (0..4).any? { |i| shown.color(x, y, 0.5, i / 5).sum(&.to_i) > 0 } } } }
    shown.show
    lit.call.should eq 0
    shown.term.badge = "MMMM"
    shown.show
    lit.call.should be > 4
  end

  it "hides the badge and the progress bar under a region over the view" do
    shown = Shown.new(20, 10)
    shown.term.badge = "MMMM"
    shown.term.report_status(:working, progress: 100)
    shown.surface.root.add("cover") { |w, h| {0, 0, w, h} }
    shown.show
    lit = (0...20).count { |x| (0...2).any? { |y| (0..4).any? { |i| shown.color(x, y, 0.5, i / 5).sum(&.to_i) > 0 } } }
    lit.should eq 0
    shown.color(1, 0, dy: 0.05).should eq({0, 0, 0})
  end

  it "paints the progress bar over the top of the first row" do
    shown = Shown.new(10, 2)
    shown.term.report_status(:working, progress: 50)
    shown.show
    blue = shown.surface.theme.rgba(Tesserula::Color.index(4))
    shown.color(1, 0, dy: 0.05).should eq({(blue & 0xff).to_u8, ((blue >> 8) & 0xff).to_u8, ((blue >> 16) & 0xff).to_u8})
    shown.color(1, 0).should eq({0, 0, 0})
    shown.color(7, 0, dy: 0.05).should eq({0, 0, 0})
  end

  it "underlines the hyperlink under the pointer while links open" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    view.terminal.link("https://example.org", &.write("ab"))
    view.terminal.write(" c")
    underline = ->(x : Int32) { surface.styles[surface.root.canvas.cells[x].style].attr.underline_style }
    pointed = ->(x : Int32) { surface.motion(x, 0, 0.5, 0.5, Tesserula::Mods::None) }
    frame(surface)
    pointed.call(0)
    frame(surface)
    underline.call(0).none?.should be_true
    view.on_link { }
    pointed.call(1)
    frame(surface)
    {underline.call(0), underline.call(1), underline.call(3)}.should eq({Tesserula::UnderlineStyle::Single,
                                                                         Tesserula::UnderlineStyle::Single, Tesserula::UnderlineStyle::None})
    pointed.call(3)
    frame(surface)
    underline.call(0).none?.should be_true
  end

  it "scrolls rows with the wheel and pixels with a touchpad, which glides on" do
    surface = Grid::Surface.new(10, 4)
    view = Terminal::View.new(surface.root)
    term = view.terminal
    term.write((1..200).join('\n'))
    scroll = ->(dy : Float64, precise : Bool, ended : Bool) do
      surface.deliver(Grid::Event::Scroll.new(surface.root, 0, 0, 0.5, 0.5, Tesserula::Mods::None, 0_u32, 0.0, dy, precise, ended))
      frame(surface)
    end
    scroll.call(-1.0, false, false)
    term.view_offset.should eq 3
    view.wheel_rows = 1
    scroll.call(1.0, false, false)
    term.view_offset.should eq 2
    surface.root.canvas.shifts.should be_empty
    scroll.call(-0.5, true, false)
    term.view_offset.should eq 2
    surface.root.canvas.shifts.map(&.dy).should eq [8]
    surface.root.canvas.shifts[0].edge[0].rune.unsafe_chr.should eq '1'
    3.times { scroll.call(-1.5, true, false) }
    term.view_offset.should eq 7
    scroll.call(0.0, true, true)
    deadline = Tesserula.now_ms + 2000
    until term.view_offset > 9 || Tesserula.now_ms > deadline
      sleep 5.milliseconds
      frame(surface)
    end
    term.view_offset.should be > 9
    surface.deliver(Grid::Event::Text.new(surface.root, "x"))
    frame(surface)
    term.view_offset.should eq 0
    surface.root.canvas.shifts.should be_empty
    view.follow_input = false
    term.scroll_view(5)
    surface.deliver(Grid::Event::Text.new(surface.root, "x"))
    term.view_offset.should eq 5
  end

  it "shows the input method's text until it ends" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    view.terminal.write("ab")
    surface.deliver(Grid::Event::Preedit.new(surface.root, "xy", 2))
    frame(surface)
    line(surface, 0).should eq "abxy"
    surface.root.cursor.should eq Grid::Cursor.new(4, 0, :bar)
    surface.deliver(Grid::Event::Preedit.new(surface.root, "", 0))
    frame(surface)
    line(surface, 0).should eq "ab"
  end

  it "stops when closed" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    view.close
    view.terminal.write("x")
    frame(surface)
    line(surface, 0).should eq ""
    other = Terminal::View.new(surface.root, view.terminal)
    frame(surface)
    line(surface, 0).should eq "x"
    other.closed?.should be_false
  end

  it "draws pieces of sized text, cut to their cells" do
    surface = Grid::Surface.new(10, 3)
    view = Terminal::View.new(surface.root)
    term = view.terminal
    term.write_sized("A", scale: 2, width: 1, part: {0, 1, 2, 1})
    term.write_sized("B", scale: 2, width: 1)
    frame(surface)
    surface.root.canvas.blocks.map { |b| {b.x, b.y, b.cols, b.rows, b.text, b.part, b.top} }
      .should eq [{0, -1, 2, 2, "A", {0, 1, 2, 1}, 0}, {2, 0, 2, 2, "B", nil, 0}]
  end

  it "lets the terminal turn its region's input method off" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    view.terminal.input_method = false
    surface.root.input_method?.should be_false
    view.terminal.input_method = true
    surface.root.input_method?.should be_true
  end

  it "draws double size rows" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    term = view.terminal
    term.write("a漢")
    term.line_size = :double_top
    term.write("\na漢")
    term.line_size = :double_bottom
    frame(surface)
    surface.root.canvas.blocks.map { |b| {b.x, b.y, b.cols, b.rows, b.text} }.should eq [{0, 0, 2, 2, "a"}, {2, 0, 4, 2, "漢"}]
    term.line_size = :single
    term.row = 0
    term.line_size = :double_width
    frame(surface)
    surface.root.canvas.blocks.map { |b| {b.x, b.y, b.cols, b.rows, b.text} }.should eq [{2, 0, 4, 1, "漢"}]
  end

  it "draws colors, the cursor and reverse video" do
    shown = Shown.new(8, 3)
    term = shown.term
    term.write("  ", Terminal::Pen.new(bg: "#ff0000"))
    term.write("  ", Terminal::Pen.new(bg: 4))
    term.colors[4] = "#0000ff"
    shown.show
    shown.color(0, 0).should eq RED
    shown.color(2, 0).should eq BLUE
    shown.color(6, 2).should eq BLACK
    term.colors[4] = "#00ff00"
    term.colors.cursor = "#0000ff"
    shown.surface.focus(shown.surface.root)
    shown.embed.active = true
    shown.show
    shown.color(2, 0).should eq GREEN
    shown.color(4, 0).should eq BLUE
    term.write("█")
    term.cursor_back
    term.colors.cursor_text = "#ff0000"
    shown.show
    shown.color(4, 0).should eq RED
    term.set_mode(:reverse_video)
    shown.show
    shown.color(6, 2).should eq WHITE
  end

  it "draws images between the cells' layers" do
    shown = Shown.new(8, 4)
    term = shown.term
    term.cursor_visible = false
    red = Terminal::Pen.new(fg: "#ff0000", bg: "#0000ff")
    term.write("██ ", red)
    under = term.place_image(solid(GREEN), cols: 4, rows: 1, at: {0, 0}, layer: :below_background)
    shown.show
    {shown.color(0, 0), shown.color(2, 0), shown.color(3, 0)}.should eq({RED, BLUE, GREEN})
    under.remove
    middle = term.place_image(solid(GREEN), cols: 4, rows: 1, at: {0, 0}, layer: :below_text)
    shown.show
    {shown.color(0, 0), shown.color(2, 0), shown.color(3, 0)}.should eq({RED, GREEN, GREEN})
    middle.remove
    term.place_image(solid(WHITE), cols: 2, rows: 1, at: {0, 0}, z: 2)
    term.place_image(solid(GREEN), cols: 4, rows: 1, at: {0, 0}, z: 1)
    shown.show
    {shown.color(0, 0), shown.color(2, 0), shown.color(4, 0)}.should eq({WHITE, GREEN, BLACK})
    term.clear_images
    shown.show
    shown.color(0, 0).should eq RED
  end

  it "redraws an image whose pixels change and plays animations" do
    shown = Shown.new(4, 2)
    term = shown.term
    pic = solid(RED)
    term.place_image(pic, cols: 2, rows: 1, at: {0, 0})
    shown.show
    shown.color(0, 0).should eq RED
    pic.draw(solid(GREEN).pixels, 0, 0, 8, 8)
    shown.show
    shown.color(0, 0).should eq GREEN
    pic.set_gap(0, 20)
    pic.add_frame(solid(BLUE).pixels, 20_000)
    pic.play
    shown.show
    sleep 40.milliseconds
    shown.show
    shown.show
    shown.color(0, 0).should eq BLUE
  end

  it "draws inline images in their cells" do
    shown = Shown.new(8, 3)
    term = shown.term
    term.cursor_visible = false
    pixels = Bytes.new(2 * 4, 255_u8)
    pixels[1] = pixels[2] = pixels[4] = pixels[6] = 0_u8 # red, green
    cw, ch = shown.embed.cell_width, shown.embed.cell_height
    inline = term.inline_image(Terminal::Image.new(2, 1, pixels), cols: 2 * ch, rows: cw)
    inline.cols.should eq 2 * ch
    part = term.inline_image(Terminal::Image.decode(Tesserula::PNG.encode(solid(BLUE, cw, ch).pixels, cw, ch)), cols: 1, rows: 1)
    term.move_to(3, 1)
    term.write_image(part)
    shown.show
    shown.color(3, 1).should eq BLUE
    shown.color(4, 1).should eq BLACK
    term.insert_lines
    shown.show
    term.move_to(0, 0)
    term.delete_lines
    shown.show
    shown.color(3, 1).should eq BLUE
    part.remove
    shown.show
    shown.color(3, 1).should eq BLACK
  end

  it "draws registered glyphs" do
    shown = Shown.new(4, 2)
    glyph = Terminal::Glyph.new(view_box: {0.0, 0.0, 1.0, 1.0}, fit: :stretch, &.fill("M0 0H1V1H0Z", "#00ff00"))
    shown.term.write("\u{100000}")
    shown.term.register_glyph('\u{100000}', glyph)
    shown.show
    shown.color(0, 0).should eq GREEN
  end

  it "draws into a host's framebuffer, only what changed the second time" do
    egl = Tesserula::Render::EGL.new
    egl.make_current
    surface = Grid::Surface.new
    view = Terminal::View.new(surface.root)
    embed = Grid::GLEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
    cw, ch = embed.cell_width, embed.cell_height
    embed.resize(10 * cw, 4 * ch)
    view.terminal.cursor_visible = false
    view.terminal.place_image(solid(BLUE), cols: 2, rows: 1, at: {4, 2})
    view.terminal.write("  ", Terminal::Pen.new(bg: "#ff0000"))
    target = Tesserula::Render::GL::Framebuffer.new(10 * cw, 4 * ch, Tesserula::Render::GL::NEAREST)
    embed.draw(target.id).should be_nil
    at = ->(x : Int32, y : Int32) do
      i = ((y * ch + ch // 2) * 10 * cw + x * cw + cw // 2) * 4
      pixels = target.read_rgba
      {pixels[i], pixels[i + 1], pixels[i + 2]}
    end
    {at.call(0, 0), at.call(4, 2)}.should eq({RED, BLUE})
    view.terminal.move_to(0, 3)
    view.terminal.write("  ", Terminal::Pen.new(bg: "#00ff00"))
    damage = embed.draw(target.id, 1).should_not be_nil
    damage.should_not be_empty
    damage.all? { |r| r.y >= 2 * ch }.should be_true
    at.call(0, 3).should eq GREEN
    target.delete
    embed.close
    egl.close
  end

  it "draws color emoji" do
    shown = Shown.new(8, 2)
    shown.term.cursor_visible = false
    shown.term.write("\u{1F7E5}\u{1F7E6}")
    shown.show
    r, g, b = shown.color(0, 0, dx: 1.0)
    (r > 150 && g < 110 && b < 110).should be_true
    r, g, b = shown.color(2, 0, dx: 1.0)
    (b > 150 && r < 110).should be_true
  end

  it "draws smooth regions between rows" do
    shown = Shown.new(4, 4)
    term = shown.term
    term.cursor_visible = false
    {RED, GREEN, BLUE}.each_with_index do |rgb, y|
      term.move_to(0, y)
      term.write("    ", Terminal::Pen.new(bg: Tesserula::Color.rgb(rgb)))
    end
    region = term.smooth_region(height: 3)
    half = term.cell_pixels[1] // 2
    region.scroll_by(half)
    shown.show
    shown.color(1, 0, dy: 0.2).should eq RED
    shown.color(1, 0, dy: 0.8).should eq GREEN
    shown.color(1, 1, dy: 0.2).should eq GREEN
    shown.color(1, 1, dy: 0.8).should eq BLUE
    region.scroll_by(-half)
    shown.show
    shown.color(1, 0, dy: 0.8).should eq RED
  end

  it "draws extra cursors and flashes for the bell" do
    shown = Shown.new(6, 2)
    term = shown.term
    term.cursor_visible = false
    term.add_cursor(2, 0, :steady_block)
    term.extra_cursor_color = "#00ff00"
    shown.show
    shown.color(2, 0).should eq GREEN
    term.remove_cursor(2, 0)
    shown.view.visual_bell = true
    term.bell
    shown.show
    shown.color(2, 0).should eq WHITE
    shown.surface.run_timers(Tesserula.now_ms + 1000)
    shown.show
    shown.color(2, 0).should eq BLACK
    term.colors.visual_bell = "#00ff00"
    term.bell
    shown.show
    shown.color(2, 0).should eq GREEN
  end

  it "blinks text unless told not to, and flashes when asked" do
    shown = Shown.new(4, 1)
    term = shown.term
    term.cursor_visible = false
    term.write("█", Terminal::Pen.new(blink: true))
    shown.show
    shown.color(0, 0).should eq WHITE
    shown.surface.run_timers(Tesserula.now_ms + 1000)
    shown.show
    shown.color(0, 0).should eq BLACK
    shown.view.blink = false
    shown.view.blink?.should be_false
    shown.show
    shown.color(0, 0).should eq WHITE
    shown.surface.run_timers(Tesserula.now_ms + 2000)
    shown.show
    shown.color(0, 0).should eq WHITE
    shown.view.flash
    shown.show
    shown.color(2, 0).should eq WHITE
  end

  it "fades text while the region has no focus" do
    shown = Shown.new(4, 1)
    shown.term.cursor_visible = false
    shown.term.write("█")
    shown.view.dim_inactive = 2.0
    shown.view.dim_inactive.should eq 1.0
    shown.view.dim_inactive = 0.5
    shown.show
    shown.color(0, 0).should eq({128_u8, 128_u8, 128_u8})
    shown.surface.focus(shown.surface.root)
    shown.show
    shown.color(0, 0).should eq WHITE
  end

  it "gives a dynamic cursor the colors of the text under it" do
    shown = Shown.new(6, 2)
    term = shown.term
    term.write(" ", Terminal::Pen.new(fg: "#ff0000", bg: "#0000ff"))
    term.move_to(0, 0)
    term.colors.cursor = "#00ff00"
    shown.surface.focus(shown.surface.root)
    shown.embed.active = true
    shown.show
    shown.color(0, 0).should eq GREEN
    term.colors.dynamic(Tesserula::Palette::CURSOR)
    shown.show
    shown.color(0, 0).should eq RED
  end

  it "scrolls, jumps to prompts and marks, and copies the last output by action" do
    hand = Hand.new(10, 3)
    t = hand.term
    t.write((1..10).join('\n') { |i| "l#{i}" })
    t.mark_prompt
    t.write("\n$ ls\n")
    t.mark_output
    t.write("out\n")
    t.mark_command_finished(0)
    hand.view.run("scroll_line_up", 2).should be_true
    t.view_offset.should eq 2
    hand.view.run("scroll_line_down", 0).should be_false
    hand.surface.perform("terminal.scroll_page_up", count: 2_i64)
    t.view_offset.should eq 6
    hand.view.run("scroll_top").should be_true
    t.view_offset.should eq t.history_size
    hand.view.run("scroll_bottom")
    t.view_offset.should eq 0
    hand.view.run("previous_prompt").should be_true
    t.view_ref(0).flags.prompt?.should be_true
    offset = t.view_offset
    hand.view.run("previous_mark").should be_true # no mark: nothing moves
    t.view_offset.should eq offset
    hand.view.run("copy_last_output").should be_true
    hand.copied.should eq ["out"]
    hand.view.run("nothing").should be_false
  end

  it "keeps the keys of jumps with nowhere to go from the program" do
    hand = Hand.new(10, 3)
    "jzg".each_char do |c|
      hand.surface.key(Tesserula::KeyEvent.new(code: c.ord.to_u32, mods: Tesserula::Mods::Control | Tesserula::Mods::Shift))
    end
    hand.keys.should be_empty
    hand.typed.should be_empty
  end

  describe "selecting" do
    it "selects with the mouse and tells who listens" do
      hand = Hand.new(12, 3)
      hand.term.write("one two-x\nthree")
      hand.drag({4, 0}, {2, 1})
      hand.heard.should eq ["two-x\nthr"]
      hand.copied.should be_empty
      hand.surface.perform("terminal.copy")
      hand.copied.should eq ["two-x\nthr"]
      hand.press(0, 0)
      hand.release(0, 0)
      hand.term.selection?.should be_false
      hand.view.copy_selection.should be_false
    end

    it "selects words, lines and blocks" do
      hand = Hand.new(12, 3)
      hand.term.write("one two-x\nthree")
      hand.drag({5, 0}, {5, 0})
      hand.term.selection?.should be_false
      hand.drag({5, 0}, {5, 0})
      hand.term.selected_text.should eq "two-x"
      hand.drag({5, 0}, {5, 0})
      hand.term.selected_text.should eq "one two-x"
      hand.drag({1, 0}, {2, 1}, Tesserula::Mods::Alt)
      hand.term.selected_text.should eq "ne\nhr"
      hand.view.copy_on_select = true
      hand.drag({0, 0}, {2, 0})
      hand.copied.should eq ["one"]
      hand.view.selectable = false
      hand.term.clear_selection
      hand.drag({0, 0}, {2, 0})
      hand.term.selection?.should be_false
    end

    it "selects text in double width rows and leaves links alone while dragging" do
      hand = Hand.new(12, 2)
      opened = 0
      hand.view.on_link { opened += 1 }
      hand.term.link("https://example.org", &.write("abcd"))
      hand.term.line_size = :double_width
      hand.draw
      hand.drag({2, 0}, {5, 0})
      hand.term.selected_text.should eq "bc"
      opened.should eq 0
      hand.drag({0, 0}, {0, 0})
      opened.should eq 1
    end

    it "draws the selection and the matches" do
      shown = Shown.new(8, 3)
      term = shown.term
      term.cursor_visible = false
      term.write("\u{a0}b  ab")
      term.select(2, 0)
      term.extend_selection(2, 0)
      shown.show
      {shown.color(2, 0), shown.color(3, 0)}.should eq({WHITE, BLACK})
      term.colors.selection_background = "#00ff00"
      shown.show
      shown.color(2, 0).should eq GREEN
      term.clear_selection
      term.search(/ (?=a)/)
      shown.show
      shown.color(3, 0).should eq({255_u8, 135_u8, 0_u8})
      shown.color(2, 0).should eq BLACK
    end
  end

  describe "the search prompt" do
    it "takes the keys and searches as they come" do
      hand = Hand.new(30, 3)
      hand.term.write("foo 1\nbar\nfoo 2\nbaz\nqux")
      hand.surface.perform("terminal.search")
      hand.type("fo")
      hand.view.searching?.should be_true
      hand.draw
      hand.prompt.should eq " Search: fo"
      hand.term.search_pattern.should_not be_nil
      hand.key(:return)
      hand.draw
      hand.term.view_offset.should eq 2
      hand.type("x")
      hand.prompt.should eq " Search: fox  (not found)"
      hand.key(:backspace)
      hand.prompt.should eq " Search: fo"
      hand.key(:escape)
      hand.view.searching?.should be_false
      hand.term.search_pattern.should be_nil
      hand.typed.should be_empty
      hand.keys.should be_empty
      hand.type("now")
      hand.typed.should eq ["n", "o", "w"]
    end
  end

  describe "copy mode" do
    it "moves, selects and copies with vi's keys" do
      hand = Hand.new(20, 3)
      hand.term.write("hello world\nabc def")
      hand.surface.perform("terminal.copy_mode")
      hand.draw
      line(hand.surface, 0).should eq "hello world    COPY"
      hand.type("gg2ly")
      hand.view.copying?.should be_false
      hand.copied.should be_empty
      hand.view.start_copy_mode
      hand.type("ggwve")
      hand.draw
      hand.surface.root.cursor.should eq Grid::Cursor.new(10, 0)
      hand.key(:return)
      hand.copied.should eq ["world"]
      hand.heard.should eq ["world"]
      hand.typed.should be_empty
      hand.draw
      line(hand.surface, 0).should eq "hello world"
    end

    it "searches and ends" do
      hand = Hand.new(20, 4)
      hand.term.write("foo 1\nbar\nfoo 2\nbaz")
      hand.view.start_copy_mode
      hand.type("?foo")
      hand.key(:return)
      hand.term.copy_cursor.should eq({0, 2})
      hand.type("n")
      hand.term.copy_cursor.should eq({0, 0})
      hand.type("N")
      hand.term.copy_cursor.should eq({0, 2})
      hand.type("V")
      hand.key(:escape)
      hand.view.copying?.should be_true
      hand.key(:escape)
      hand.view.copying?.should be_false
      hand.view.start_copy_mode
      hand.term.alternate_screen = true
      hand.draw
      hand.view.copying?.should be_false
    end

    it "follows the mouse" do
      hand = Hand.new(20, 3)
      hand.term.write("hello world")
      hand.view.start_copy_mode
      hand.drag({0, 0}, {4, 0})
      hand.term.copy_cursor.should eq({4, 0})
      hand.type("y")
      hand.copied.should eq ["hello"]
    end
  end

  it "reaches the host's clipboard and colors the pointer" do
    surface = Grid::Surface.new(10, 2)
    view = Terminal::View.new(surface.root)
    term = view.terminal
    answers = [] of Bytes? | Array(String)
    term.read_clipboard("image/png") { |data| answers << data }
    term.clipboard_types { |types| answers << types }
    answers.should eq [nil, [] of String]
    copied = [] of String
    surface.copier = ->(text : String) { copied << text; nil }
    term.copy({"text/html" => "<i>", "text/plain" => "i"})
    copied.should eq ["i"]

    held = { {false, {"image/png" => Bytes[1]}}, {true, {} of String => Bytes} }.to_h
    surface.clipboard_host = Grid::ClipboardHost.new(
      ->(data : Hash(String, Bytes), primary : Bool) { held[primary] = data; nil },
      ->(mime : String, primary : Bool, reply : Bytes? -> Nil) { reply.call(held[primary][mime]?) },
      ->(primary : Bool, reply : Array(String) -> Nil) { reply.call(held[primary].keys) })
    answers.clear
    term.read_clipboard("image/png") { |data| answers << data }
    term.copy({"a/b" => "x"}, :primary)
    term.clipboard_types(:primary) { |types| answers << types }
    answers.should eq [Bytes[1], ["a/b"]]

    surface.motion(1, 1, 0.5, 0.5, Tesserula::Mods::None)
    surface.pointer_colors.should be_nil
    term.colors.pointer_foreground = "#ff0000"
    surface.pointer_colors.should eq Grid::PointerColors.new({255_u8, 0_u8, 0_u8}, {255_u8, 255_u8, 255_u8})
    term.colors.reset
    surface.pointer_colors.should be_nil
  end

  it "shows one terminal per region" do
    surface = Grid::Surface.new(10, 2)
    Terminal::View.new(surface.root)
    expect_raises(ArgumentError) { Terminal::View.new(surface.root) }
  end
end
