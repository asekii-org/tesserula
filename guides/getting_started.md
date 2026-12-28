---
title: Getting started
description: Open a first window with a terminal, read input, show several terminals, and use threads.
tags: [window, terminal, view, input, threads]
---

# Getting started

## What to require

| Require               | Gives                                                                    |
|-----------------------|--------------------------------------------------------------------------|
| `tesserula`           | `Terminal`, `View` and the grid with its embeds                          |
| `tesserula/window`    | `Window`, a Wayland window showing a surface                             |
| `tesserula/program`   | `Program`, a program on a pseudo-terminal ([Programs](programs.md))      |
| `tesserula/vt`        | `VT::Emulator`, which reads escape sequences ([Escape sequences](vt.md)) |
| `tesserula/vt/runner` | `VT::Runner`: a program in a view, read by an emulator                   |

A screen without drawing, for tests and tools, is `Terminal` alone: require
[vtutil](https://github.com/asekii-org/vtutil), or its `vtutil/vt/report` for the
status and resume reports a program sends.

Building an app compiles shaders with `slangc` from
[Slang](https://github.com/shader-slang/slang/releases). It takes the one named in
`SLANGC` or found on `PATH`. Without either, the first build downloads about 30 MB
from GitHub, checks its SHA-256 and keeps it in `~/.cache/gfxutil/slangc`. From then
on that copy goes before `PATH`; `SLANGC` still overrides it. Crystal shows nothing
during the download, so that build only looks slow. It works on Linux with glibc, on
x86_64 and aarch64, and needs `curl`, `tar` and `sha256sum`.

Running an app needs a GPU driver with OpenGL 4.3.

## The parts

- A `Terminal` holds the text, the cursor and everything else a terminal knows.
  You change it with method calls.
- A `Grid::Surface` is a grid of cells made of `Grid::Region`s.
- A `View` shows a terminal in a region and gives it the region's size.
- A `Window` or an embed (see [Embedding](embedding.md)) puts the surface on the
  screen and feeds it input.

## A first window

```crystal
surface = Tesserula::Grid::Surface.new
view = Tesserula::View.new(surface.root)
term = view.terminal
term.write("Hello\n> ")

window = Tesserula::Window.new(surface, title: "hello", cells: {80, 24})
window.serve(view)
```

`Window#serve` lets the window act on what the terminal asks for: its title,
notifications, links. `window.run` shows the window until it closes, so it comes
last.

## Input

There is no program behind the terminal: keys come to you as events of the
region, and nothing shows unless you write it.

```crystal
surface.root.on(Tesserula::Grid::Event::Text) { |ev| term.write(ev.text) }
surface.root.on(Tesserula::Grid::Event::Paste) { |ev| term.write(ev.text) }
surface.root.on(Tesserula::Grid::Event::Input) do |ev|
  next if ev.key.action.release?
  term.write("\n> ") if ev.key.key == Tesserula::Key::Return
end
surface.root.focus
```

- `Text` is typed or composed text, `Input` every key no shortcut took.
- `Press`, `Release`, `Click`, `Motion` and `Scroll` are the mouse, in cells;
  `Scroll#detail` says the device and where a touchpad gesture is.
- `ev.stop` keeps an event from parent regions.

Shortcuts are actions with keys:

```crystal
surface.action("clear", "Clear the screen") do
  term.erase_display(:all)
  term.move_to(0, 0)
end
surface.bind("ctrl+l", "clear")
```

## Several terminals

A region can hold others. Each view takes one:

```crystal
left = surface.root.add("left") { |width, height| {0, 0, width // 2, height} }
right = surface.root.add("right") { |width, height| {width // 2, 0, width - width // 2, height} }
logs = Tesserula::View.new(left)
shell = Tesserula::View.new(right)
```

Make one `Window` per process: the connection to the compositor belongs to one
thread, and each window runs on its own.

## Threads

Use a terminal and its surface on the thread that runs them: inside event
handlers, actions and timers. From anywhere else, go through `Surface#update`:

```crystal
spawn do
  3.times do |i|
    sleep 1.second
    surface.update { term.write("tick #{i}\n") }
  end
end
```

`Surface#after` and `#every` run blocks on the right thread by themselves.
