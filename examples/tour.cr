# A tour of the terminal: everything on screen is made by calls, no escape
# sequence is written.
#
#   crystal run examples/tour.cr
#
# Type to write, ctrl+l clears, the wheel scrolls the history, the mouse
# selects, ctrl+shift+c copies, ctrl+shift+f searches, ctrl+shift+space starts
# copy mode, ctrl+shift+q quits.
require "../src/tesserula"
require "../src/tesserula/window"

alias Terminal = Tesserula::Terminal
alias Pen = Tesserula::Terminal::Pen

# A picture of *width* x *height* pixels, fading between two colors.
def gradient(width : Int32, height : Int32, shift : Int32 = 0) : Bytes
  pixels = Bytes.new(width * height * 4, 255_u8)
  height.times do |y|
    width.times do |x|
      i = (y * width + x) * 4
      pixels[i] = (x * 255 // width).to_u8
      pixels[i + 1] = ((y * 255 // height + shift) % 256).to_u8
      pixels[i + 2] = 180_u8
    end
  end
  pixels
end

PROMPT = "> "

surface = Tesserula::Grid::Surface.new(80, 26)
view = Terminal::View.new(surface.root)
window = Tesserula::Window.new(surface, title: "tesserula", cells: {80, 26})
term = view.terminal

term.on(Terminal::Event::Title) { |ev| window.title = ev.text }
view.on_link { |link| Tesserula::Window.open(link.uri) }
view.visual_bell = true

term.update do
  term.title = "tesserula tour"
  term.write_sized("tesserula", scale: 3)
  term.move_to(0, 4)

  term.write("bold ", Pen.new(bold: true))
  term.write("italic ", Pen.new(italic: true))
  term.write("curly", Pen.new(underline: :curly, underline_color: "tomato"))
  term.write(" ")
  term.write("struck", Pen.new(struck: true))
  term.write(" ")
  term.write("overline", Pen.new(overline: true))
  term.write(" ")
  term.write("blink", Pen.new(blink: true))
  term.write(" ")
  term.link("https://crystal-lang.org") { |t| t.write("a hyperlink", Pen.new(fg: 12, underline: :single)) }
  term.write("\n\n")
  16.times { |i| term.write("   ", Pen.new(bg: i)) }
  term.write("\n\n")

  heart = Terminal::Glyph.new(view_box: {0.0, 0.0, 24.0, 24.0}, width: 2) do |g|
    g.fill "M12 21C5 15 2 12 2 8a5 5 0 0 1 10-2 5 5 0 0 1 10 2c0 4-3 7-10 13Z", "#ff5566"
  end
  term.register_glyph('\u{100000}', heart)
  term.write("a glyph of its own: \u{100000}  and a picture that plays: ")

  picture = Terminal::Image.new(64, 64, gradient(64, 64), gap: 60)
  (1...16).each { |i| picture.add_frame(gradient(64, 64, i * 16), 60) }
  picture.play
  term.place_image(picture, rows: 3)
  term.write("\n\n")

  term.line_size = :double_width
  term.write("double width\n\n")
  term.report_status(:done, title: "tour")
  term.write(PROMPT)
end

# The status line holds what fits: write it again for each width.
status = -> do
  term.write_status do |line|
    line.carriage_return
    line.erase_line
    line.write(" ctrl+l clears   ctrl+shift+q quits ", Pen.new(reverse: true))
  end
end
status.call
term.on(Terminal::Event::Resized) { status.call }

surface.root.on(Tesserula::Grid::Event::Text) { |ev| term.write(ev.text) }
surface.root.on(Tesserula::Grid::Event::Paste) { |ev| term.write(ev.text) }
surface.root.on(Tesserula::Grid::Event::Input) do |ev|
  next if ev.key.action.release?
  case ev.key.key
  when .try &.return?
    term.write("\n#{PROMPT}")
  when .try &.backspace?
    x, y = term.cursor
    # A wide character takes two cells.
    width = x > 1 && term.cell(x - 1, y).attr.wdummy? ? 2 : 1
    if x > PROMPT.size
      term.cursor_back(width)
      term.erase_chars(width)
    end
  end
end

surface.action("clear", "Clear the screen") do
  term.erase_display(:all)
  term.move_to(0, 0)
  term.write(PROMPT)
end
surface.action("quit", "Quit the tour") { window.close }
surface.bind("ctrl+l", "clear")
surface.bind("ctrl+shift+q", "quit")
surface.root.focus
window.run
