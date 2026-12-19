# How long a frame takes, by what changed on the terminal: drawn by the GPU
# into a framebuffer, waited for, without reading pixels back.
#
#   crystal run --release bench/frames.cr
require "../src/tesserula"

alias Terminal = Tesserula::Terminal
alias Grid = Tesserula::Grid
alias GL = Tesserula::Render::GL

# Milliseconds each case runs.
RUN = 400.0

# The cases: what is done to the terminal before each frame.
CASES = {
  "one character" => ->(view : Terminal::View, i : Int32) { view.terminal.write(i % 80 == 79 ? '\r' : 'x') },
  "one line"      => ->(view : Terminal::View, i : Int32) { view.terminal.write("line #{i} of the output\n") },
  "whole screen"  => ->(view : Terminal::View, i : Int32) do
    view.terminal.move_to(0, 0)
    row = String.build { |io| view.terminal.cols.times { |x| io << ('!'.ord + (x + i) % 90).chr } }
    view.terminal.rows.times { |y| view.terminal.move_to(0, y); view.terminal.write(row) }
  end,
  "selection" => ->(view : Terminal::View, i : Int32) do
    view.terminal.extend_selection(i % view.terminal.cols, i % view.terminal.rows)
  end,
  "search" => ->(view : Terminal::View, i : Int32) { view.terminal.search_next(i.even?); nil },
}

egl = Tesserula::Render::EGL.new
egl.make_current

{ {80, 24}, {240, 67}, {480, 135} }.each do |cols, rows|
  surface = Grid::Surface.new(cols, rows)
  view = Terminal::View.new(surface.root)
  embed = Grid::GLEmbed.new(surface, Grid::Font.new("monospace", 12.0), padding: 0)
  width, height = cols * embed.cell_width, rows * embed.cell_height
  embed.resize(width, height)
  target = GL::Framebuffer.new(width, height, GL::NEAREST)
  puts "#{cols} x #{rows} cells, #{width} x #{height} pixels"
  CASES.each do |name, change|
    view.terminal.reset
    view.terminal.write(Array.new(rows * 2) { |y| "some text to look at, row #{y}" }.join('\n'))
    view.terminal.select(0, 0) if name == "selection"
    view.terminal.search("text") if name == "search"
    embed.draw(target.id)
    times = [] of Float64
    start = Tesserula.now_ms
    while Tesserula.now_ms - start < RUN
      before = Tesserula.now_ms
      change.call(view, times.size)
      embed.draw(target.id, 1)
      GL.finish
      times << Tesserula.now_ms - before
    end
    times.sort!
    puts "  %-14s median %6.2f ms   95%% %6.2f ms" % {name, times[times.size // 2], times[times.size * 95 // 100]}
  end
  view.close
  target.delete
  embed.close
end
egl.close
