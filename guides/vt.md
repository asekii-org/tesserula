---
title: Escape sequences
description: Run a shell or any other program in a view, its escape sequences read by an emulator.
tags: [emulator, escape-sequences, shell, programs]
---

# Escape sequences

`Tesserula::VT` runs programs in a view. Its `Emulator`, from
[vtutil](https://github.com/asekii-org/vtutil), reads the escape sequences of xterm,
DEC and kitty into calls of a `Terminal` and gives the program its keyboard,
mouse, pastes and reports. vtutil's guides tell
[how to use it without a window](https://github.com/asekii-org/vtutil/blob/main/guides/vt.md) and
[which call stands for which sequence](https://github.com/asekii-org/vtutil/blob/main/guides/protocols.md).

| Require               | Gives                                                    |
|-----------------------|----------------------------------------------------------|
| `tesserula/vt`        | `VT::Emulator`: bytes in, terminal calls and replies out |
| `tesserula/vt/runner` | `VT::Runner`: an emulator and a `Program` on a `View`    |

## A shell in a window

```crystal
require "tesserula/window"
require "tesserula/vt/runner"

surface = Tesserula::Grid::Surface.new(100, 30)
view = Tesserula::View.new(surface.root)
window = Tesserula::Window.new(surface, title: "shell", cells: {100, 30})
window.serve(view)

runner = Tesserula::VT::Runner.new(view)
runner.program.on_exit { window.close }
runner.start # or runner.start(["htop"])

surface.root.focus
window.run
```

- `start` runs the user's shell without *argv*, with `TERM=xterm-256color`,
  `TERM_PROGRAM` and `TERM_PROGRAM_VERSION` from the emulator's `Options#name`
  and `#version`, and `TERM_FEATURES`.
- `close` stops the program.
- Programs that ask for focus reports (mode 1004) get the region's focus
  while the window has it, and the window's.
- `connect` mirrors a program that runs elsewhere, such as on a server: feed
  what it writes to `receive`, set its size with `mirror_size`; keys, text,
  pastes, the mouse and the window's focus go to the input block (the region's
  focus is the server's to report), replies to queries are dropped. Show what came
  before with a [capture](https://github.com/asekii-org/vtutil/blob/main/guides/vt.md#captures) fed to `receive`.
- `hand_off` and `adopt` keep the program over an `exec` (see
  [Programs](programs.md)).
- tmux in control mode (`tmux -CC`) shows its panes over the view, laid out
  as tmux lays out the window; keys go to the pane with the focus, a click
  focuses a pane. `tmux_panes` returns them while tmux runs.

`crystal run examples/shell.cr -- htop` shows it.
