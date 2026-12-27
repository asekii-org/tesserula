# tesserula for agents

Crystal shard: a terminal screen driven by method calls, drawn on the GPU and
embeddable, and an emulator that reads programs' escape sequences into those
calls. Linux only. The
[guides](guides/getting_started.md) explain each part; read the one you need.

## Using it

- `require "tesserula"`: `Terminal`, `Terminal::View`, `Grid`.
  `tesserula/term`: only `Terminal`, headless. `tesserula/window`: `Window`
  (Wayland, fenestra). `tesserula/program`: `Program`, `PTY`, `Resume` (a
  program on a pseudo-terminal; its output is not read).
- `tesserula/vt`: `VT::Emulator`, headless; `feed` bytes, `take_output` or
  `on_output` for replies. `tesserula/vt/runner`: `VT::Runner`, an emulator
  and a `Program` on a `Terminal::View`; `start`, `close`. Programs get
  `TERM=xterm-256color`. `tesserula/vt/report`: `VT::Report`, the OSC 7501
  and 7577 reports a program sends.
- Minimal app: `Grid::Surface.new` → `Terminal::View.new(surface.root)` →
  `view.terminal.write(...)` → `Window.new(surface)` → `window.serve(view)` →
  `window.run` (blocks).
- Nothing typed shows by itself: write it in a handler of
  `Grid::Event::Text`, and call `region.focus`.
- Positions are 0-based, `x, y`. Colors are `Int32` palette indices, names,
  `#rrggbb` or `Color`.
- `write` does not read escape sequences. `"\n"` returns to column 0.
- Off the surface's thread, wrap every use of a terminal in
  `surface.update { }`. Handlers, actions and timers are on it.
- One `Window` per process, one view per terminal and region.
- Enum arguments autocast: `term.erase_display(:all)`.
- Building an app needs `slangc`: `SLANGC`, else the one a build downloaded, else
  `PATH`, else the build downloads it once (gfxutil's `GL::SlangCompiler`). A
  running program never downloads it.

| Want                                  | Use                                              |
|---------------------------------------|--------------------------------------------------|
| styled text                           | `write(text, Pen.new(fg: 1, bold: true))`        |
| many changes in one frame             | `term.update { }`                                |
| clear                                 | `erase_display(:all)` and `move_to(0, 0)`        |
| an image                              | `place_image(Image.read(path), cols: 20)`        |
| a status line                         | `write_status { }`; again on `Event::Resized`    |
| read the screen in a test             | `row_text(y)`, `cell(x, y)`, `text`              |
| the call for an escape sequence       | [guides/protocols.md](guides/protocols.md)       |

Test code that writes to a terminal without a window:

```crystal
term = Tesserula::Terminal.new(20, 3)
term.write("ok\n")
term.row_text(0) # => "ok"
```

## Working on it

### Layout

| Path                         | Holds                                                         |
|------------------------------|---------------------------------------------------------------|
| `src/tesserula/base/`        | colors, keys, cells, PNG, gestures, motion                    |
| `src/tesserula/term/`        | `Terminal`, a file per topic; `page/` and `screen/` its model |
| `src/tesserula/term/view/`   | selection, search, copy mode, scrolling of `Terminal::View`   |
| `src/tesserula/grid/`        | surface, regions, events, actions, embeds                     |
| `src/tesserula/render/`      | GPU drawing: glyphs, sprites, atlases, passes, Slang shaders  |
| `src/tesserula/window/`      | `Window#serve`, notifications, recolored pointers             |
| `src/tesserula/program/`     | `Program`, `PTY`, resume records and rules                    |
| `src/tesserula/vt/`          | `VT::Emulator`: parser, options, state; `runner.cr`, `tmux/`  |
| `src/tesserula/vt/emulator/` | a file per topic; `dispatch.cr` holds the CSI and ESC tables  |

`term/` must not require `grid/` or `render/`; only `term/view.cr` does.
`vt/` requires only `term/`; only `vt/runner.cr` and `vt/runner/` require
the grid and `program/`.

### Rules

- `Screen`, `PageList` and `Graphics` are internal. Public methods of `Terminal`
  call them and then `touch` (something changed), or `damage` (draw everything
  again); without either, the view shows nothing new.
- A view draws in `Surface#before_frame`, rows with `RowFlags::Dirty` only. What
  changes without the terminal changing needs `redraw`, or a flag checked in
  `View#draw`.
- What a terminal wants from its host is an event (`term/events.cr`): add it to
  `AnyEvent`, handle it in `View#heard` or `Window#serve`, and list it in
  `guides/host.md`.
- Only the thread of `Window#run` talks to the compositor: wrap calls of
  `@native` in hooks with `here { }`.
- A commented `private def` inside a `record ... do` block breaks `crystal docs`
  (a compiler bug). Reopen the `struct` after the `record` instead.
- New protocol support: method, spec, a guide in `guides/protocols/` and its
  row in `guides/protocols.md`.

### Rules of `vt/`

- The emulator uses only the public API of `Terminal`. When it falls short,
  extend `Terminal` (method, spec, row in `guides/protocols.md`).
- Modes the terminal has are read and set on it (`mode?`, `set_mode`); the
  emulator keeps only the others. The terminal's `Newline` mode stays off: the
  emulator does LNM itself.
- State of the screen lives in the terminal: pen, title and color stacks, saved
  modes, character sets, smooth regions by id, kitty images and placements by
  id (`image_store`). The emulator keeps only what the wire needs: chunked
  payloads, report strings, id allocation, keyboard flags.
- C0 controls call `index`, `carriage_return`, `tab`, `backspace`; never
  `write` them.
- New sequence: a handler in the topic's file in `vt/emulator/`, an entry in
  the dispatch table or the `case` of `osc.cr`, a spec in `spec/vt/`, and a
  line in `guides/vt.md` when it is a new protocol.
- Replies driven by the host (not by `feed`) call `flush` themselves.
- Reading the clipboard or title, file transfer and opening URLs stay off by
  default (`Emulator::Options`).
- Specs use the `Rig` of `spec/vt/spec_helper.cr`, which answers the methods of
  the emulator and the terminal; it cannot pass blocks.

### Checks

```sh
crystal spec                              # all; spec/live needs sway
crystal spec spec/term                    # fast, most of the terminal
crystal spec spec/vt                      # the emulator
crystal tool format --check src spec examples bench
crystal docs src/tesserula.cr src/tesserula/window.cr src/tesserula/vt/runner.cr
crystal run --release bench/frames.cr     # time per frame
crystal run examples/tour.cr              # look at it
crystal run examples/shell.cr -- htop     # a program through the emulator
crystal run examples/terminal-browser.cr  # an embed, shown by a browser
crystal run examples/terminal-in-terminal.cr # an embed, shown by a terminal with kitty graphics
crystal run examples/window-types.cr         # a grid as every kind of window, one by one
```

- Specs draw on the GPU: EGL with dma-buf export and a color emoji font.
- `spec/live` uses a real window in a headless sway with a virtual keyboard and
  pointer (poltergeist), and is skipped without sway. `TESSERULA_SHOTS=DIR`
  saves a screenshot per example. Changing the output scale there needs a visible
  pointer: wlroots crashes on an invisible one.
- `LZ4_SLOW=1` also runs the exhaustive compression spec.
- `shard.override.yml` (not in git) points dependencies at local checkouts.

The render and grid layers were copied from asekii, the base types, the screen
model, the escape sequence parser and many handlers of `vt/` from termutil;
fixes do not flow between them by themselves.
