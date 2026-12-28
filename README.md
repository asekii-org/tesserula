# tesserula

An embeddable terminal for Crystal, drawn on the GPU and driven by method
calls. What programs do with escape sequences is a typed API here: styled text,
cursor and editing, history, hyperlinks, images and animation, vector glyphs,
smooth scrolling, the clipboard, notifications. The terminal itself and the
emulator that reads programs' escape sequences come from
[vtutil](https://github.com/asekii-org/vtutil), which works without a window;
tesserula draws them, feeds them input and runs programs in them. To draw a grid
without a terminal, use [gridutil](https://github.com/asekii-org/gridutil), which
draws tesserula's.

## Installation

```yaml
dependencies:
  tesserula:
    github: asekii-org/tesserula
```

Needs Linux, Crystal 1.22, the development files of EGL, FreeType, HarfBuzz and
Fontconfig (for windows also Wayland and xkbcommon). Building an app also takes
the Slang compiler `slangc`: without one, the first build downloads it from
GitHub (about 30 MB, kept in `~/.cache/gfxutil/slangc`).

## Usage

```crystal
require "tesserula"
require "tesserula/window"

surface = Tesserula::Grid::Surface.new
view = Tesserula::View.new(surface.root)
term = view.terminal

term.write("error", Tesserula::Terminal::Pen.new(fg: "tomato", bold: true))
term.write(" in ")
term.link("https://crystal-lang.org") { |t| t.write("app.cr") }
term.write("\n> ")

surface.root.on(Tesserula::Grid::Event::Text) { |ev| term.write(ev.text) }
surface.root.focus

window = Tesserula::Window.new(surface, title: "demo")
window.serve(view)
window.run
```

`crystal run examples/tour.cr` shows more; `crystal run examples/shell.cr`
runs a shell, `crystal run examples/terminal-browser.cr` one in a browser tab,
`crystal run examples/terminal-in-terminal.cr` one inside another terminal.
`crystal run examples/window-types.cr` shows a grid as every kind of window:
dialog, menu, panel, wallpaper and more.

## Guides

- [Getting started](guides/getting_started.md): a first window, input, threads
- [The terminal](https://github.com/asekii-org/vtutil/blob/main/guides/terminal.md): text, cursor, editing, screens, history
- [Images, glyphs and smooth scrolling](guides/graphics.md)
- [The view](guides/view.md): selection, search, copy mode, scrolling, looks
- [Custom shaders](guides/shaders.md): effects over the window, as in kitty
- [The host](guides/host.md): title, notifications, clipboard, marks, events
- [Programs](guides/programs.md): a program on a pseudo-terminal, resume reports
- [Escape sequences](guides/vt.md): a shell or any other program in a window
- [Embedding](guides/embedding.md): in an OpenGL app or a toolkit of your own
- [Protocols](https://github.com/asekii-org/vtutil/blob/main/guides/protocols.md): which call stands for which escape sequence

`crystal docs` builds the API reference. [AGENTS.md](AGENTS.md) sums up the shard
for coding agents and tells how to work on it.
