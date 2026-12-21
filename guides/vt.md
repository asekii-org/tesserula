# Escape sequences

`Tesserula::VT` reads the escape sequences of xterm, DEC and kitty and turns
them into calls of a `Terminal`. The program gets its keyboard, mouse, pastes
and reports as the bytes it expects.

| Require               | Gives                                                           |
|-----------------------|-----------------------------------------------------------------|
| `tesserula/vt`        | `VT::Emulator`: bytes in, terminal calls and replies out        |
| `tesserula/vt/runner` | `VT::Runner`: an emulator and a `Program` on a `Terminal::View` |
| `tesserula/vt/report` | `VT::Report`: the status and resume reports a program sends     |

## A shell in a window

```crystal
require "tesserula/window"
require "tesserula/vt/runner"

surface = Tesserula::Grid::Surface.new(100, 30)
view = Tesserula::Terminal::View.new(surface.root)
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
  focus is the server's to report), replies to queries are dropped. Show what came before with a capture (see below) fed to `receive`.
- `hand_off` and `adopt` keep the program over an `exec` (see
  [Programs](programs.md)).
- tmux in control mode (`tmux -CC`) shows its panes over the view, laid out
  as tmux lays out the window; keys go to the pane with the focus, a click
  focuses a pane. `tmux_panes` returns them while tmux runs.

`crystal run examples/shell.cr -- htop` shows it.

## Without a window

An `Emulator` needs no screen and no program:

```crystal
require "tesserula/vt"

term = Tesserula::Terminal.new(80, 24)
emulator = Tesserula::VT::Emulator.new(term)
emulator.feed("\e[1mhello\r\n\e[6n")
term.row_text(0)                 # => "hello"
String.new(emulator.take_output) # => "\e[2;1R"
```

- `feed` takes bytes; `take_output` or `on_output` gives the replies.
- `Emulator::Options` turns on reading the clipboard or the title, file
  transfer and opening URLs; all are off by default.
- What a program wants that is not the terminal's goes to callbacks of the
  emulator: `on_drag`, `on_tmux`, `on_activation`, `on_resume`,
  `on_signal_key`, `on_clipboard_ask`.
- A drag from a program on another machine (OSC 72 with a different machine
  id) asks it for the files of its URI list and hands the target copies in a
  temporary directory, kept until the next such drag. `drag_finished` passes
  on the action the target confirmed, which programs need before deleting
  what they moved.

## Captures

`capture` writes the screen as the escape sequences that recreate it; fed to
the emulator of a fresh terminal of the same size, it gives the same rows,
history, marks and cursor:

```crystal
copy = Tesserula::VT::Emulator.new(Tesserula::Terminal.new(term.cols, term.rows))
copy.feed(emulator.capture(state: true))
```

- `history: false` leaves the history out.
- `state: true` adds the titles, the alternate screen when in use, keyboard
  protocol flags, modes and margins: what a mirror of the program needs.
- `images: true` adds the images, placements and animations as kitty
  graphics, with a private key `K` for what kitty graphics cannot say
  (images kept by no id, their shape and layer).
- `state: true` also carries the colors the program changed.
- `Terminal#html` writes the screen as HTML.

`save` writes all of it to a file, compressed and versioned; `load` puts it
back, the terminal's size included, and raises `Emulator::SaveError` for
anything else:

```crystal
File.open("session.tvt", "w") { |file| emulator.save(file) }
File.open("session.tvt") { |file| emulator.load(file) }
```

## What it reads

- VT100 to VT500: cursor, editing, margins, tabs, character sets, modes,
  reports, rectangles, pages, the status line and VT52
- xterm: SGR with colors and underline styles, mouse tracking and encodings,
  bracketed paste, focus, titles, window operations, color queries, XTGETTCAP,
  XTVERSION, XTPUSHSGR, modifyOtherKeys
- kitty: keyboard, graphics with animation, unicode placeholders, indexed
  colors and reading, notifications (OSC 99), file
  transfer with deltas (`kitten transfer --transmit-deltas`), clipboard, pointer shapes, sized text, multiple cursors, color
  schemes, detailed mouse events (5523) with the scrolling device and gesture
- Sixel and iTerm2 images; the glyph protocol
- Hyperlinks (OSC 8), shell integration (OSC 7, 133, 633), systemd contexts
  (OSC 3008), notifications and progress (OSC 9, 777), clipboard (OSC 52), the
  app id (OSC 176)
- Synchronized output (2026), smooth scrolling regions (2254), drag and drop
  (OSC 72), activation tokens (5524), opening URLs (5525), program status
  (7501), program resume (OSC 7577), tmux control mode

[Protocols](protocols.md) lists the call each sequence becomes.
