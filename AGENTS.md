# tesserula for agents

Crystal shard: a terminal screen driven by method calls (no escape sequence
parser, no PTY), drawn on the GPU and embeddable. Linux only. The
[guides](guides/getting_started.md) explain each part; read the one you need.

## Using it

- `require "tesserula"`: `Terminal`, `Terminal::View`, `Grid`.
  `tesserula/term`: only `Terminal`, headless. `tesserula/window`: `Window`
  (Wayland, fenestra). `tesserula/program`: `Program`, `PTY`, `Resume` (a
  program on a pseudo-terminal; its output is not read).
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
- Building an app needs `slangc` (`PATH` or `SLANGC`).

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
| `src/tesserula/render/`      | GPU drawing: glyphs, atlases, passes, Slang shaders           |
| `src/tesserula/window/`      | `Window#serve`, notifications, recolored pointers             |
| `src/tesserula/program/`     | `Program`, `PTY`, resume records and rules                    |

`term/` must not require `grid/` or `render/`; only `term/view.cr` does.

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

### Checks

```sh
crystal spec                              # all; spec/live needs sway
crystal spec spec/term                    # fast, most of the terminal
crystal tool format --check src spec examples bench
crystal docs src/tesserula.cr src/tesserula/window.cr
crystal run --release bench/frames.cr     # time per frame
crystal run examples/tour.cr              # look at it
```

- Specs draw on the GPU: EGL with dma-buf export and a color emoji font.
- `spec/live` uses a real window in a headless sway with a virtual keyboard and
  pointer (poltergeist), and is skipped without sway. `TESSERULA_SHOTS=DIR`
  saves a screenshot per example. Changing the output scale there needs a visible
  pointer: wlroots crashes on an invisible one.
- `LZ4_SLOW=1` also runs the exhaustive compression spec.
- `shard.override.yml` (not in git) points dependencies at local checkouts.

The render and grid layers were copied from asekii, the base types and the screen
model from termutil; fixes do not flow between them by themselves.
