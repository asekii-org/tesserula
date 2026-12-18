require "spec"
require "../../src/tesserula/grid"

private alias Grid = Tesserula::Grid

# The default theme's cursor color.
private CURSOR = Grid::Theme::DEFAULT.cursor_rgba

private def key(char : Char, mods = Tesserula::Mods::None, action = Tesserula::KeyAction::Press) : Tesserula::KeyEvent
  Tesserula::KeyEvent.new(code: char.ord.to_u32, mods: mods, action: action, text: mods.none? ? char.to_s : "")
end

describe Grid::Surface do
  it "sizes the root to the surface" do
    s = Grid::Surface.new(20, 5)
    s.cols.should eq 20
    s.rows.should eq 5
    s.root.width.should eq 20
    s.resize(30, 6)
    s.root.height.should eq 6
  end

  it "reads its size in cells as columns and rows or as width and height" do
    s = Grid::Surface.new(20, 5)
    {s.width, s.height}.should eq({20, 5})
    s.size.should eq({20, 5})
    s.resize(30, 6)
    {s.cols, s.rows, s.width, s.height}.should eq({30, 6, 30, 6})
    s.size.should eq({30, 6})
  end

  it "lays out children when the parent resizes" do
    s = Grid::Surface.new(20, 10)
    side = s.root.add("side") { |w, h| {0, 0, w // 2, h} }
    side.width.should eq 10
    s.resize(40, 10)
    side.width.should eq 20
    s["side"].should be side
  end

  it "drops unused styles and renumbers the cells" do
    s = Grid::Surface.new(10, 2)
    r = s.root.add("r", 0, 0, 10, 2)
    r.paint do |p|
      p.clear
      10.times { |i| p.text(i, 0, "x", Grid::Style.new(fg: i)) }
    end
    r.paint { |p| p.text(0, 1, "y", Grid::Style.new(fg: "#123456")) }
    r.paint { |p| p.clear }
    r.paint { |p| p.text(0, 0, "z", Grid::Style.new(fg: 3)) }
    before = s.styles.size
    s.compact_styles
    s.styles.generation.should eq 1
    s.styles.size.should be < before
    s.styles[r.canvas[0, 0]?.not_nil!.style].fg.should eq Tesserula::Color.index(3)
  end

  it "rejects duplicate names" do
    s = Grid::Surface.new
    s.root.add("a", 0, 0, 1, 1)
    expect_raises(ArgumentError) { s.root.add("a", 0, 0, 1, 1) }
  end

  it "paints text with tags and finds them under the pointer" do
    s = Grid::Surface.new(20, 5)
    list = s.root.add("list", 2, 1, 10, 3)
    list.draw { |p| p.text(0, 1, "item", tag: 7_u32) }
    hits = [] of {UInt32, Int32, Int32}
    list.on(Grid::Event::Click) { |ev| hits << {ev.tag, ev.x, ev.y} }
    s.press(4, 2, 0.5, 0.5, 1, Tesserula::Mods::None)
    s.release(4, 2, 0.5, 0.5, 1, Tesserula::Mods::None)
    hits.should eq [{7_u32, 2, 1}]
  end

  it "counts double clicks" do
    s = Grid::Surface.new(10, 3)
    counts = [] of Int32
    s.root.on(Grid::Event::Click) { |ev| counts << ev.count }
    2.times do |i|
      s.press(1, 1, 0.0, 0.0, 1, Tesserula::Mods::None)
      s.release(1, 1, 0.0, 0.0, 1, Tesserula::Mods::None, now: 1000.0 + i * 100)
    end
    counts.should eq [1, 2]
  end

  it "bubbles events to ancestors until stopped" do
    s = Grid::Surface.new(10, 5)
    outer = s.root.add("outer", 0, 0, 10, 5)
    inner = outer.add("inner", 1, 1, 3, 3, focusable: true)
    seen = [] of String
    s.root.on(Grid::Event::Text) { |_| seen << "root" }
    outer.on(Grid::Event::Text) { |ev| seen << "outer"; ev.stop }
    inner.on(Grid::Event::Text) { |ev| seen << "inner:#{ev.text}" }
    inner.focus
    s.key(key('x'))
    seen.should eq ["inner:x", "outer"]
  end

  it "routes keys to actions by region, mode and globally" do
    s = Grid::Surface.new
    a = s.root.add("a", 0, 0, 5, 5, focusable: true)
    log = [] of String
    s.action("save") { |c| log << "save:#{c.region.try(&.name)}" }
    s.action("top") { |c| log << "top:#{c["n"]}" }
    s.action("local") { |_| log << "local" }
    s.bind("ctrl+s", "save")
    s.bind("g g", "top", n: 1)
    a.bind("x", "local")
    a.focus
    s.key(key('s', Tesserula::Mods::Control))
    s.key(key('g'), now: 0.0)
    s.key(key('g'), now: 10.0)
    s.key(key('x'))
    log.should eq ["save:a", "top:1", "local"]
  end

  it "turns unbound keys into text and swallows pending sequences" do
    s = Grid::Surface.new
    s.action("top") { }
    s.bind("g g", "top")
    text = [] of String
    s.root.on(Grid::Event::Text) { |ev| text << ev.text }
    s.key(key('a'))
    s.key(key('g'))
    text.should eq ["a"]
  end

  it "offers the keys that continue a sequence, waits for them and cancels it on Escape" do
    s = Grid::Surface.new
    log = [] of String
    s.action("tab.new", title: "New tab") { log << "new" }
    s.action("pane.zoom", title: "Zoom") { log << "zoom" }
    s.bind("ctrl+b c", "tab.new")
    s.bind("ctrl+b z", "pane.zoom")
    s.bind("ctrl+b w x", "pane.zoom")
    shown = [] of {String, Array(Grid::KeyHint)}
    s.key_hinter = ->(keys : String, hints : Array(Grid::KeyHint)) { shown << {keys, hints}; nil }
    s.key_hints = true
    text = [] of String
    s.root.on(Grid::Event::Text) { |ev| text << ev.text }
    s.key(key('b', Tesserula::Mods::Control), now: 0.0)
    shown.should eq [{"ctrl+b", [Grid::KeyHint.new("c", "New tab"), Grid::KeyHint.new("z", "Zoom"),
                                 Grid::KeyHint.new("w", nil)]}]
    s.key(key('w'), now: 1.0)
    shown.last.should eq({"ctrl+b w", [Grid::KeyHint.new("x", "Zoom")]})
    s.key(key('x'), now: 60_000.0)
    log.should eq ["zoom"]
    shown.last.should eq({"", [] of Grid::KeyHint})
    s.key(key('b', Tesserula::Mods::Control))
    s.key(Tesserula::KeyEvent.new(Tesserula::Key::Escape))
    shown.last[1].should be_empty
    s.key(key('z'))
    text.should eq ["z"]
    log.should eq ["zoom"]
    s.key_hints = false
    count = shown.size
    s.key(key('b', Tesserula::Mods::Control), now: 0.0)
    s.key(key('c'), now: 5000.0)
    shown.size.should eq count
    log.should eq ["zoom"]
    text.should eq ["z", "c"]
  end

  it "prefers the active mode over global bindings" do
    s = Grid::Surface.new
    log = [] of String
    s.action("a") { log << "a" }
    s.action("b") { log << "b" }
    s.bind("q", "a")
    s.mode("insert").bind("q", "b")
    s.push_mode("insert")
    s.key(key('q'))
    s.pop_mode
    s.key(key('q'))
    log.should eq ["b", "a"]
  end

  it "raises for unknown actions" do
    expect_raises(ArgumentError) { Grid::Surface.new.perform("nope") }
  end

  it "moves the focus and tells regions" do
    s = Grid::Surface.new
    a = s.root.add("a", 0, 0, 1, 1, focusable: true)
    b = s.root.add("b", 1, 0, 1, 1, focusable: true)
    log = [] of String
    a.on(Grid::Event::Focus) { log << "focus a" }
    a.on(Grid::Event::Blur) { log << "blur a" }
    b.on(Grid::Event::Focus) { log << "focus b" }
    s.focus_next
    s.focus_next
    s.focused.should be b
    log.should eq ["focus a", "blur a", "focus b"]
  end

  it "tells the focused region when the window gains or loses the focus" do
    s = Grid::Surface.new
    a = s.root.add("a", 0, 0, 1, 1, focusable: true)
    log = [] of String
    a.on(Grid::Event::Activate) { log << "activate" }
    a.on(Grid::Event::Deactivate) { log << "deactivate" }
    s.active = false
    log.should be_empty
    a.focus
    s.active = true
    s.active = true
    s.active = false
    log.should eq ["activate", "deactivate"]
  end

  it "hits the topmost visible region" do
    s = Grid::Surface.new(10, 10)
    a = s.root.add("a", 0, 0, 5, 5)
    b = s.root.add("b", 2, 2, 5, 5)
    s.region_at(3, 3).should be b
    b.visible = false
    s.region_at(3, 3).should be a
    a.raise_to_top
    b.visible = true
    s.region_at(3, 3).should be a
  end

  it "scrolls content within bounds" do
    s = Grid::Surface.new(10, 10)
    r = s.root.add("r", 0, 0, 5, 5)
    r.content_size = {5, 20}
    r.scroll_by(0, 100)
    r.scroll_y.should eq 15
    r.scroll_to(0, -3)
    r.scroll_y.should eq 0
  end

  it "runs timers" do
    s = Grid::Surface.new
    runs = 0
    t = s.every(10) { runs += 1 }
    s.run_timers(Tesserula.now_ms + 25)
    runs.should eq 1
    t.cancel
    s.run_timers(Tesserula.now_ms + 100)
    runs.should eq 1
  end
end

describe Grid::Screen do
  it "clips children to their parents and resolves styles" do
    s = Grid::Surface.new(10, 3)
    box = s.root.add("box", 1, 0, 3, 1)
    child = box.add("c", 1, 0, 10, 1)
    child.draw { |p| p.text(0, 0, "abcdef", Grid::Style.new(fg: "#ff0000")) }
    screen = Grid::Screen.new
    screen.compose(s, s.root, 8, 16)
    String.build { |io| 10.times { |x| io << screen.inks[x].rune.chr } }.should eq "  ab      "
    screen.inks[2].fg.should eq 0xff0000ff_u32
  end

  it "blanks a wide cell cut in half" do
    s = Grid::Surface.new(4, 1)
    r = s.root.add("r", 0, 0, 3, 1)
    r.content_size = {6, 1}
    r.draw { |p| p.text(0, 0, "a宽b") }
    r.scroll_to(2, 0)
    screen = Grid::Screen.new
    screen.compose(s, s.root, 8, 16)
    screen.inks[0].rune.should eq 0x20
  end

  it "draws the focused region's cursor" do
    s = Grid::Surface.new(4, 2)
    r = s.root.add("r", 0, 0, 4, 2, focusable: true)
    r.cursor = Grid::Cursor.new(1, 1)
    r.focus
    screen = Grid::Screen.new
    screen.compose(s, s.root, 8, 16)
    screen.caret.should eq Grid::Screen::Caret.new(1, 1, Grid::CursorShape::Block, true, CURSOR, 0, 0, {0, 0, 4, 2})
  end

  it "draws an idle cursor hollow while another region has the focus" do
    s = Grid::Surface.new(8, 2)
    a = s.root.add("a", 0, 0, 4, 2, focusable: true)
    b = s.root.add("b", 4, 0, 4, 2, focusable: true)
    a.cursor = Grid::Cursor.new(1, 1, Grid::CursorShape::Bar)
    b.cursor = Grid::Cursor.new(0, 0)
    b.focus
    screen = Grid::Screen.new
    screen.compose(s, s.root, 8, 16)
    screen.idle_carets.should be_empty
    a.idle_cursor = true
    screen.compose(s, s.root, 8, 16)
    screen.idle_carets.should eq [Grid::Screen::Caret.new(1, 1, Grid::CursorShape::Block, false, CURSOR, 0, 0, {0, 0, 4, 2})]
    screen.caret.should eq Grid::Screen::Caret.new(4, 0, Grid::CursorShape::Block, true, CURSOR, 0, 0, {4, 0, 8, 2})
    a.focus
    screen.compose(s, s.root, 8, 16)
    screen.idle_carets.should be_empty
    screen.caret.try(&.shape).should eq Grid::CursorShape::Bar
  end

  it "lists the bindings a region tries, nearest first" do
    s = Grid::Surface.new(20, 5)
    a = s.root.add("a", 0, 0, 10, 5, focusable: true)
    s.action("save", "Save the file") { }
    s.bind("ctrl+s", "save").bind("q", "quit")
    s.mode("insert").bind("escape", "normal")
    a.bind("q", "close", to: "x").bind("g g", "top")
    s.action?("save").try(&.description).should eq "Save the file"
    s.action?("nope").should be_nil
    a.bindings.map(&.keys).should eq ["q", "g g"]
    s.push_mode("insert")
    s.focus(a)
    s.bindings.should eq [
      Grid::Binding.new("q", "close", {"to" => "x"} of String => Grid::Arg), Grid::Binding.new("g g", "top"),
      Grid::Binding.new("escape", "normal"), Grid::Binding.new("ctrl+s", "save"),
    ]
    s.bindings(s.root).map(&.action).should eq ["normal", "save", "quit"]
    s.mode("insert").bindings.size.should eq 1
  end

  it "takes the pointer shape from the region under the pointer" do
    s = Grid::Surface.new(20, 10)
    shapes = [] of Tesserula::PointerShape
    s.pointer_watcher = ->(shape : Tesserula::PointerShape) { shapes << shape; nil }
    side = s.root.add("side", 0, 0, 10, 10)
    inner = side.add("inner", 0, 0, 5, 5)
    side.pointer = Tesserula::PointerShape::Text
    s.motion(7, 7, 0.0, 0.0, Tesserula::Mods::None)
    s.pointer.should eq Tesserula::PointerShape::Text
    s.motion(2, 2, 0.0, 0.0, Tesserula::Mods::None)
    s.pointer.should eq Tesserula::PointerShape::Text
    inner.pointer = Tesserula::PointerShape::Pointer
    s.pointer.should eq Tesserula::PointerShape::Pointer
    s.motion(15, 2, 0.0, 0.0, Tesserula::Mods::None)
    s.pointer.should eq Tesserula::PointerShape::Default
    shapes.should eq [Tesserula::PointerShape::Default, Tesserula::PointerShape::Text, Tesserula::PointerShape::Pointer, Tesserula::PointerShape::Default]
  end

  it "delivers files dropped from another program" do
    s = Grid::Surface.new(20, 10)
    side = s.root.add("side", 0, 0, 10, 10)
    got = nil
    side.on(Grid::Event::Dropped) { |ev| got = {ev.x, ev.y, ev.paths, ev.text} }
    s.dropped(3, 4, 0.0, 0.0, ["/tmp/a"], nil)
    got.should eq({3, 4, ["/tmp/a"], nil})
  end

  it "marks motion out of the surface and drags out while a button is held" do
    s = Grid::Surface.new(10, 3)
    outs = [] of Bool
    s.root.on(Grid::Event::Motion) { |ev| outs << ev.outside? }
    s.start_drag("x").should be_false
    s.motion(9, 2, 0.0, 0.0, Tesserula::Mods::None, outside: true)
    s.press(1, 1, 0.0, 0.0, 1, Tesserula::Mods::None)
    s.start_drag("x").should be_false
    got = [] of {String?, Array(String)}
    s.dragger = ->(text : String?, paths : Array(String)) { got << {text, paths}; true }
    s.motion(9, 2, 0.0, 0.0, Tesserula::Mods::None, outside: true)
    s.start_drag("x", ["/tmp/a"]).should be_true
    got.should eq [{"x", ["/tmp/a"]}]
    outs.should eq [false, true]
  end
end
