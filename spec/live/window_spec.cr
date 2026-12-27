require "spec"
require "file_utils"
require "poltergeist"
require "../../src/tesserula"
require "../../src/tesserula/window"

# A terminal in a real Wayland window, used the way a person does: a headless
# sway, a virtual keyboard and pointer, the compositor's clipboard and
# screenshots. Skipped without sway.
#
# `TESSERULA_SHOTS=DIR` saves a screenshot at the end of each example.

private alias Terminal = Tesserula::Terminal
private alias View = Tesserula::View
private alias Grid = Tesserula::Grid
private alias Mods = Poltergeist::Mods

private WIDTH  = 800
private HEIGHT = 600
private FONT   = Grid::Font.new("monospace", 12.0)
private RED    = {255_u8, 0_u8, 0_u8}
private GREEN  = {0_u8, 255_u8, 0_u8}
private BLUE   = {0_u8, 0_u8, 255_u8}
private WHITE  = {255_u8, 255_u8, 255_u8}
private BLACK  = {0_u8, 0_u8, 0_u8}
private GRAY   = {128_u8, 128_u8, 128_u8}

# Another program's window, which this one runs as to take the focus away.
if ENV["TESSERULA_OTHER_WINDOW"]?
  Tesserula::Window.new(Grid::Surface.new, title: "other", font: FONT).run
  exit
end

# Paints the pointer into the output, where screenshots show it.
ENV["WLR_NO_HARDWARE_CURSORS"] = "1"
private SESSION = Poltergeist::Nested.available? ? Poltergeist::Nested.new(WIDTH, HEIGHT).tap(&.export) : nil
Spec.after_suite { SESSION.try &.close }

# Waits until the block holds; raises after five seconds.
private def wait_for(what : String, file = __FILE__, line = __LINE__, & : -> Bool) : Nil
  deadline = Tesserula.now_ms + 5000
  until yield
    fail "no #{what} within 5 s", file, line if Tesserula.now_ms > deadline
    sleep 10.milliseconds
  end
end

# Runs the block, which holds expectations, until they all pass; raises the
# last failure after five seconds. Input reaches the window and shows in a
# frame some time after it is sent, later on a busy machine.
private def eventually(& : ->) : Nil
  deadline = Tesserula.now_ms + 5000
  loop do
    begin
      return yield
    rescue ex : Spec::AssertionFailed | NilAssertionError
      raise ex if Tesserula.now_ms > deadline
      sleep 10.milliseconds
    end
  end
end

# An app with a terminal in its window, `TOP` rows below the window's edge and
# as many above its bottom, that writes what is typed.
private class App
  TOP = 2

  getter session : Poltergeist::Nested
  getter surface = Grid::Surface.new(theme: Grid::Theme.new(foreground: "#ffffff", background: "#000000", cursor: "#808080"))
  getter view : View
  getter window : Tesserula::Window
  getter typed = [] of String
  getter opened = [] of String
  @done = Channel(Exception?).new

  def self.open(& : App ->) : Nil
    session = SESSION || pending!("needs sway")
    app = new(session)
    begin
      yield app
      ENV["TESSERULA_SHOTS"]?.try do |dir|
        app.settle
        session.screenshot.save(File.join(dir, "#{Time.utc.to_unix_ms}.png"))
      end
    ensure
      app.close
    end
  end

  def initialize(@session)
    region = @surface.root.add("shell") { |w, h| {0, TOP, w, Math.max(h - 2 * TOP, 1)} }
    @view = View.new(region)
    @view.on_link { |link| @opened << link.uri }
    region.on(Grid::Event::Text) do |ev|
      @typed << ev.text
      term.write(ev.text)
    end
    region.on(Grid::Event::Paste) { |ev| term.write(ev.text) }
    region.on(Grid::Event::Input) do |ev|
      next if ev.key.action.release?
      term.newline if ev.key.key == Tesserula::Key::Return
      if ev.key.key == Tesserula::Key::Backspace
        term.backspace
        term.erase_chars
      end
    end
    region.focus
    @window = Tesserula::Window.new(@surface, title: "live", font: FONT, padding: 0)
    spawn do
      @window.run
      @done.send nil
    rescue ex
      @done.send ex
    end
    wait_for("window") { @window.focused? && @surface.synchronize { term.cols } > 20 }
    settle
    # The output can still show the window of the example before.
    wait_for("first frame") { color(0, 0) == GRAY }
  end

  def close : Nil
    @window.close
    @done.receive.try { |ex| raise ex }
  end

  def term : Terminal
    @view.terminal
  end

  # Runs the block on the terminal as its window's thread may.
  def update(&block : Terminal ->) : Nil
    @surface.update { block.call(term) }
    settle
  end

  # Reads from the terminal.
  def ask(& : Terminal -> T) : T forall T
    @surface.synchronize { yield term }
  end

  # Returns what the block reads from the terminal once it stays the same
  # for a few frames, as after smooth scrolling ends.
  def still(& : Terminal -> T) : T forall T
    last = ask { |t| yield t }
    loop do
      settle
      now = ask { |t| yield t }
      return now if now == last
      last = now
    end
  end

  # Gives the window time to take input and show a frame.
  def settle : Nil
    sleep 80.milliseconds
  end

  def cell : {Int32, Int32}
    @cell ||= Grid::Embed.cell_size(FONT)
  end

  @cell : {Int32, Int32}? = nil

  # The middle of the terminal's cell *x*, *y* on the output.
  def at(x : Int32, y : Int32) : {Int32, Int32}
    cw, ch = cell
    {x * cw + cw // 2, (y + TOP) * ch + ch // 2}
  end

  def drag(from : {Int32, Int32}, to : {Int32, Int32}) : Nil
    @session.pointer.move_to(*at(*from))
    @session.pointer.press
    @session.pointer.move_to(*at(*to))
    @session.pointer.release
    settle
  end

  def click(x : Int32, y : Int32, count : Int32 = 1) : Nil
    @session.pointer.move_to(*at(x, y))
    @session.pointer.click(count: count)
    settle
  end

  def tap(key : Poltergeist::Key, mods : Mods = Mods::None) : Nil
    @session.keyboard.tap(key, mods)
    settle
  end

  def type(text : String) : Nil
    @session.keyboard.type(text)
    settle
  end

  def selected : String?
    ask(&.selected_text)
  end

  # The output without the pointer over the cells.
  def shoot : Poltergeist::Screenshot
    @session.pointer.move_to(WIDTH - 1, HEIGHT - 1)
    @session.screenshot
  end

  # The color of the output in the terminal's cell *x*, *y* (see `#at`), moved
  # by fractions of a cell.
  def color(x : Int32, y : Int32, dx = 0.0, dy = 0.0, shot = shoot) : {UInt8, UInt8, UInt8}
    cw, ch = cell
    px, py = at(x, y)
    r, g, b, _ = shot[px + (dx * cw).round.to_i, py + (dy * ch).round.to_i]
    {r, g, b}
  end
end

private CTRL_SHIFT = Mods::Control | Mods::Shift

describe "a terminal in a window" do
  it "takes typing, return, backspace and held keys" do
    App.open do |app|
      app.session.keyboard.press(:a)
      wait_for("repeats") { app.typed.size > 5 }
      app.session.keyboard.release(:a)
      app.settle
      count = app.typed.size
      app.settle
      eventually { app.typed.size.should eq count }
      app.update(&.reset)
      app.type("Hello, World! 1+1")
      app.tap(:enter)
      app.type("abc")
      app.tap(:backspace)
      eventually { app.ask { |t| {t.row_text(0), t.row_text(1), t.cursor} }.should eq({"Hello, World! 1+1", "ab", {2, 1}}) }
    end
  end

  it "selects characters, words, lines and blocks with the mouse" do
    App.open do |app|
      app.update(&.write("one two-x three\nfour five"))
      app.drag({4, 0}, {3, 1})
      eventually { app.selected.should eq "two-x three\nfour" }
      wait_for("the primary selection") { app.session.primary_selection.text == "two-x three\nfour" }
      app.click(5, 0)
      app.selected.should be_nil
      sleep 450.milliseconds
      app.click(5, 0, 2)
      eventually { app.selected.should eq "two-x" }
      sleep 450.milliseconds
      app.click(5, 0, 3)
      eventually { app.selected.should eq "one two-x three" }
      app.session.keyboard.hold(Mods::Alt) { app.drag({1, 0}, {2, 1}) }
      eventually { app.selected.should eq "ne\nou" }
    end
  end

  it "scrolls on while a drag is held past the edge" do
    App.open do |app|
      app.update(&.write((1..200).join('\n')))
      app.session.pointer.move_to(*app.at(2, 1))
      app.session.pointer.press
      app.session.pointer.move_to(*app.at(0, -1))
      wait_for("scrolling") { app.ask(&.view_offset) > 10 }
      app.session.pointer.release
      app.settle
      offset = app.ask(&.view_offset)
      eventually { app.selected.not_nil!.lines.size.should be > 10 }
      sleep 150.milliseconds
      eventually { app.ask(&.view_offset).should eq offset }
    end
  end

  it "copies to and pastes from the compositor's clipboard" do
    App.open do |app|
      app.update(&.write("copy me"))
      app.drag({0, 0}, {3, 0})
      app.tap(:c, CTRL_SHIFT)
      eventually { app.session.clipboard.text.should eq "copy" }
      app.session.clipboard.text = " pasted ünï"
      app.settle
      app.tap(:v, CTRL_SHIFT)
      wait_for("paste") { app.ask(&.row_text(0)) == "copy me pasted ünï" }
      app.session.primary_selection.text = "!"
      app.settle
      app.session.pointer.move_to(*app.at(0, 3))
      app.session.pointer.click(:middle)
      wait_for("primary paste") { app.ask(&.row_text(0)) == "copy me pasted ünï!" }
      app.typed.should be_empty
    end
  end

  it "searches from the prompt and keeps the keys to itself" do
    App.open do |app|
      app.update { |t| t.write("needle 1\n" + "hay\n" * 60 + "needle 2\n" + "hay\n" * 60) }
      app.tap(:f, CTRL_SHIFT)
      app.type("needle")
      first = app.ask(&.view_offset)
      first.should be > 0
      eventually { app.color(0, app.ask(&.rows) - 1, dx: -0.4).should eq({255_u8, 255_u8, 0_u8}) }
      app.tap(:enter)
      second = app.ask(&.view_offset)
      second.should be > first
      app.tap(:enter, Mods::Shift)
      eventually { app.ask(&.view_offset).should eq first }
      app.type("zz")
      app.ask(&.search_pattern).should_not be_nil
      app.tap(:escape)
      app.ask(&.search_pattern).should be_nil
      app.typed.should be_empty
      app.type("x")
      eventually { app.typed.should eq ["x"] }
    end
  end

  it "selects and copies in copy mode" do
    App.open do |app|
      app.update(&.write("alpha beta\ngamma delta"))
      app.tap(:space, CTRL_SHIFT)
      app.type("ggwve")
      app.type("y")
      eventually { app.session.clipboard.text.should eq "beta" }
      app.surface.synchronize { app.view.copying? }.should be_false
      app.tap(:space, CTRL_SHIFT)
      app.type("gg")
      app.type("/del")
      app.tap(:enter)
      eventually { app.ask(&.copy_cursor).should eq({6, 1}) }
      app.type("V")
      app.tap(:enter)
      eventually { app.session.clipboard.text.should eq "gamma delta" }
      app.tap(:space, CTRL_SHIFT)
      app.drag({0, 0}, {4, 0})
      app.type("y")
      eventually { app.session.clipboard.text.should eq "alpha" }
      app.typed.should be_empty
    end
  end

  it "scrolls the history with a wheel and a touchpad" do
    App.open do |app|
      app.update(&.write((1..300).join('\n')))
      app.session.pointer.move_to(*app.at(5, 5))
      app.session.pointer.wheel(-2)
      wait_for("the wheel's scrolling") { app.ask(&.view_offset) > 0 }
      wheel = app.still(&.view_offset)
      app.session.pointer.scroll(dy: -app.cell[1] * 4)
      app.session.pointer.scroll_end
      wait_for("the touchpad's scrolling") { app.ask(&.view_offset) > wheel }
      app.session.pointer.wheel(100)
      wait_for("the bottom") { app.ask(&.view_offset) == 0 }
    end
  end

  it "opens a clicked link, not one a drag ends on" do
    App.open do |app|
      app.update { |t| t.link("https://example.org/a", &.write("a link")) }
      app.drag({0, 0}, {4, 0})
      app.opened.should be_empty
      app.click(2, 0)
      eventually { app.opened.should eq ["https://example.org/a"] }
    end
  end

  it "rewraps when the window resizes" do
    App.open do |app|
      app.update(&.write("x" * 70))
      app.session.command("floating enable")
      app.session.command("resize set 400 300")
      wait_for("resize") { app.ask(&.cols) == 400 // app.cell[0] }
      cols = 400 // app.cell[0]
      eventually { app.ask { |t| {t.row_text(0).size, t.row_text(1).size} }.should eq({cols, 70 - cols}) }
      app.session.command("floating disable")
      wait_for("resize back") { app.ask(&.row_text(0)).size == 70 }
    end
  end

  it "stays sharp and in place on scaled outputs" do
    App.open do |app|
      app.update { |t| t.write("ab", Terminal::Pen.new(bg: "#ff0000")) }
      {1.5, 2.0}.each do |scale|
        app.session.scale = scale
        cw, ch = Grid::Embed.cell_size(FONT, scale)
        y = App::TOP * ch
        seen = nil
        wait_for("a sharp frame at scale #{scale}") do
          shot = app.shoot
          seen = {shot[2 * cw - 1, y + 1], shot[2 * cw + 1, y + 1], shot[cw, y - 2]}.map { |c| {c[0], c[1], c[2]} }
          seen == {RED, GRAY, BLACK}
        end
      end
    ensure
      app.session.scale = 1.0
    end
  end

  it "hollows the cursor when another window takes the focus" do
    App.open do |app|
      wait_for("the cursor") { app.color(0, 0) == GRAY }
      # /proc/self/exe runs this binary even when `crystal spec` replaced
      # the file meanwhile, which leaves `Process.executable_path` nil.
      other = Process.new("/proc/self/exe", env: {"TESSERULA_OTHER_WINDOW" => "1"})
      begin
        wait_for("focus change") { !app.window.focused? }
        wait_for("the hollow cursor") { app.color(0, 0) == BLACK }
      ensure
        other.terminate
        other.wait
      end
      wait_for("focus") { app.window.focused? }
      wait_for("the cursor") { app.color(0, 0) == GRAY }
    end
  end

  it "draws images, animations, glyphs and the status line" do
    App.open do |app|
      solid = ->(rgb : {Int32, Int32, Int32}) do
        pixels = Bytes.new(16 * 16 * 4, 255_u8)
        256.times { |i| rgb.each_with_index { |v, k| pixels[i * 4 + k] = v.to_u8 } }
        pixels
      end
      app.update do |t|
        t.cursor_visible = false
        picture = Terminal::Image.new(16, 16, solid.call({255, 0, 0}), gap: 150)
        picture.add_frame(solid.call({0, 255, 0}), 150)
        picture.play
        t.place_image(picture, cols: 4, rows: 2, at: {0, 0})
        t.place_image(Terminal::Image.new(16, 16, solid.call({0, 0, 255})), cols: 4, rows: 2, at: {6, 0})
        t.register_glyph('\u{100000}', Terminal::Glyph.new(view_box: {0.0, 0.0, 1.0, 1.0}, fit: :stretch, &.fill("M0 0H1V1H0Z", "#00ff00")))
        t.move_to(12, 0)
        t.write('\u{100000}')
        t.write_status(&.write("    ", Terminal::Pen.new(bg: "#ff0000")))
      end
      status_row = app.ask(&.rows)
      wait_for("the image, glyph and status line") do
        shot = app.shoot
        app.color(7, 1, shot: shot) == BLUE && app.color(12, 0, shot: shot) == GREEN &&
          app.color(1, status_row, shot: shot) == RED
      end
      seen = Set({UInt8, UInt8, UInt8}).new
      wait_for("both frames") { seen << app.color(1, 0); seen.size == 2 }
      seen.should eq Set{RED, GREEN}
    end
  end

  it "blinks text and shows text being composed" do
    App.open do |app|
      app.update do |t|
        t.cursor_visible = false
        t.write("██", Terminal::Pen.new(blink: true))
      end
      wait_for("the text drawn") { app.color(0, 0) != GRAY }
      seen = Set({UInt8, UInt8, UInt8}).new
      wait_for("both phases") { seen << app.color(0, 0); seen.size == 2 }
      seen.should eq Set{WHITE, BLACK}
      app.update(&.cursor_visible=(true))
      next unless app.session.input_method.active?
      app.session.input_method.commit("é")
      wait_for("composed text") { app.typed == ["é"] }
    end
  end

  it "shares data of any type with other programs" do
    App.open do |app|
      png = Tesserula::PNG.encode(Bytes[1, 2, 3, 255], 1, 1)
      app.update { |t| t.copy({"image/png" => png, "text/plain" => "dot"}) }
      eventually { app.session.clipboard.read("image/png").should eq png }
      eventually { app.session.clipboard.text.should eq "dot" }
      app.session.clipboard.set({"text/html" => "<b>".to_slice})
      app.settle
      got = [] of Bytes? | Array(String)
      app.update do |t|
        t.clipboard_types { |types| got << types }
        t.read_clipboard("text/html") { |data| got << data }
        t.read_clipboard("image/png") { |data| got << data }
      end
      wait_for("answers") { app.surface.synchronize { got.size == 3 } }
      got.should eq [["text/html"], "<b>".to_slice, nil]
    end
  end

  it "reports how a drag it started goes" do
    App.open do |app|
      mimes = ["text/plain"]
      statuses = [] of Grid::DragStatus
      dropped = [] of String?
      app.update do
        source = app.surface.root.add("source", 0, 4, 10, 3)
        source.on(Grid::Event::Press) do |ev|
          ev.stop
          app.surface.offer_drag(mimes) do |u|
            statuses << u.status
            u.request.try &.reply("dragged".to_slice)
          end
        end
        target = app.surface.root.add("target", 20, 4, 10, 3)
        target.on(Grid::Event::Dropped) { |ev| dropped << ev.text }
      end
      drag = -> do
        app.surface.synchronize { statuses.clear }
        app.session.pointer.move_to(*app.at(2, 3))
        app.session.pointer.press
        app.settle
        app.session.pointer.move_to(*app.at(15, 3))
        app.settle
        app.session.pointer.move_to(*app.at(24, 3))
        app.settle
        app.session.pointer.release
      end

      drag.call
      eventually { app.surface.synchronize { statuses.last? }.should eq Grid::DragStatus::Finished }
      app.surface.synchronize do
        statuses.should contain(Grid::DragStatus::Request)
        statuses.should_not contain(Grid::DragStatus::Cancelled)
        dropped.should eq ["dragged"]
      end

      # Nothing takes this type.
      mimes = ["application/x-unknown"]
      drag.call
      eventually { app.surface.synchronize { statuses.last? }.should eq Grid::DragStatus::Cancelled }
      app.surface.synchronize { statuses.should_not contain(Grid::DragStatus::Finished) }
    end
  end

  it "serves the terminal: title, app id, size and state of the window" do
    App.open do |app|
      app.window.serve(app.view)
      app.update(&.title=("served"))
      wait_for("title") { app.session.windows.any?(&.title.== "served") }
      app.update(&.app_id=("org.example.served"))
      wait_for("app id") { app.session.windows.any?(&.app_id.== "org.example.served") }
      app.update(&.app_id=(""))
      wait_for("own app id") { app.session.windows.any?(&.app_id.== "tesserula") }
      app.session.command("floating enable")
      app.settle
      app.update(&.request_size(50, 12))
      wait_for("size") { app.ask(&.size) == {50, 12} }
      app.update(&.window_action(:fullscreen_on))
      wait_for("fullscreen") { app.window.fullscreen? }
      app.update(&.window_action(:fullscreen_toggle))
      wait_for("normal size") { !app.window.fullscreen? }
    end
  end

  it "shows notifications and hears of clicks" do
    dir = File.tempname("tesserula-notify")
    Dir.mkdir(dir)
    path = ENV["PATH"]
    # Stands in for the desktop: keeps its arguments, says the number 7, clicks
    # the second button once told to and ends when interrupted.
    File.write("#{dir}/notify-send", <<-SH, 0o755)
      #!/bin/sh
      printf '%s\\n' "$@" > #{dir}/arguments
      trap 'exit 0' INT
      echo 7
      while :; do
        [ -e #{dir}/click ] && rm #{dir}/click && echo 1
        sleep 0.05
      done
      SH
    ENV["PATH"] = "#{dir}:#{path}"
    App.open do |app|
      app.window.serve(app.view)
      heard = [] of Int32? | String
      note = nil
      app.update do |t|
        t.notify("skipped", occasion: :unfocused)
        note = t.notify("Done", "a < b", id: "build", urgency: :low, buttons: ["Show", "Again"], timeout: 3.seconds)
        note.not_nil!.on_activate { |button| heard << button }.on_close { heard << "closed" }
      end
      wait_for("notify-send") { File.exists?("#{dir}/arguments") && !File.read("#{dir}/arguments").empty? }
      app.settle
      first = File.read_lines("#{dir}/arguments")
      first.should contain "--urgency=low"
      first.should contain "--action=1=Again"
      first.should contain "--expire-time=3000"
      first.last(3).should eq ["--", "Done", "a &lt; b"]
      File.touch("#{dir}/click")
      wait_for("click") { app.surface.synchronize { heard.size == 1 } }
      app.surface.update { note.not_nil!.close }
      wait_for("close") { app.surface.synchronize { heard.size == 2 } }
      heard.should eq [1, "closed"]
      arguments = -> { File.read_lines("#{dir}/arguments") }
      # The first is gone: nothing to replace.
      app.update(&.notify("Second", id: "build").on_activate { heard << "second" }.on_close { heard << "replaced" })
      wait_for("second") { arguments.call.includes?("Second") }
      arguments.call.none?(&.starts_with?("--replace-id")).should be_true
      sleep 150.milliseconds
      app.update(&.notify("Third", id: "build").on_activate { |button| heard << button })
      wait_for("replacement") { arguments.call.includes?("--replace-id=7") }
      wait_for("end of the second") { app.surface.synchronize { heard.last == "replaced" } }
      File.touch("#{dir}/click")
      # The button is out of range for it, so only its end can be heard.
      app.settle
      eventually { app.surface.synchronize { heard.dup }.should eq [1, "closed", "replaced"] }
    end
  ensure
    ENV["PATH"] = path if path
    FileUtils.rm_rf(dir) if dir
  end

  it "shows the pointer in the terminal's colors" do
    App.open do |app|
      app.session.pointer.move_to(*app.at(20, 10))
      app.update do |t|
        t.colors.pointer_foreground = "#ff0000"
        t.colors.pointer_background = "#00ff00"
      end
      x, y = app.at(20, 10)
      app.settle
      shot = app.session.screenshot
      around = [] of {UInt8, UInt8, UInt8}
      (-24..24).each { |dy| (-24..24).each { |dx| c = shot[x + dx, y + dy]; around << {c[0], c[1], c[2]} } }
      around.any? { |(r, g, b)| r > 150 && g < 90 && b < 60 }.should be_true
    end
  end

  it "takes custom shaders while it runs, and lets go of them" do
    source = "startgroup\nshaders lower_half\nendgroup\n"
    halves = Tesserula::Render::ShaderPipeline.parse(source, [Path[__DIR__, "../render/shaders"]])
    App.open do |app|
      cols, rows = app.surface.synchronize { {app.term.cols, app.term.rows} }
      # The last cell of the terminal, and one next to the cursor's row.
      low, high = {cols - 1, rows - 1}, {cols - 1, 1}
      app.color(*low).should eq BLACK
      app.window.shaders = [halves]
      wait_for("the shader") { app.color(*low) == RED }
      app.color(*high).should eq BLACK
      app.color(0, 0).should eq GRAY
      app.update(&.write("typed"))
      wait_for("the text under the shader") { app.color(0, 0) != GRAY }
      app.color(*low).should eq RED
      app.window.shaders = [] of Tesserula::Render::ShaderPipeline
      wait_for("the plain picture") { app.color(*low) == BLACK }
    end
  end
end
