# tesserula for agents

Crystal shard: draws terminals on the GPU, in a window or embedded, and runs
programs in them. The terminal and the emulator are those of
[vtutil](https://github.com/asekii-org/vtutil); `Tesserula` includes `VTUtil` and
`Tesserula::VT` too, so `Tesserula::Terminal` is `VTUtil::Terminal`. Linux only.
The [guides](guides/getting_started.md) explain each part; read the one you need.

## Using it

- `require "tesserula"`: `Terminal`, `View`, `Grid`.
  Without drawing, require `vtutil` instead. `tesserula/window`: `Window`
  (Wayland, fenestra). `tesserula/program`: `Program`, `PTY`, `Resume` (a
  program on a pseudo-terminal; its output is not read).
- `tesserula/vt`: vtutil's `VT::Emulator`, headless; `feed` bytes,
  `take_output` or `on_output` for replies. `tesserula/vt/runner`: `VT::Runner`, an emulator
  and a `Program` on a `View`; `start`, `close`. Programs get
  `TERM=xterm-256color`.
- Minimal app: `Grid::Surface.new` → `View.new(surface.root)` →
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

| Want                            | Use                                                                                      |
|---------------------------------|------------------------------------------------------------------------------------------|
| styled text                     | `write(text, Pen.new(fg: 1, bold: true))`                                                |
| many changes in one frame       | `term.update { }`                                                                        |
| clear                           | `erase_display(:all)` and `move_to(0, 0)`                                                |
| an image                        | `place_image(Image.read(path), cols: 20)`                                                |
| a status line                   | `write_status { }`; again on `Event::Resized`                                            |
| read the screen in a test       | `row_text(y)`, `cell(x, y)`, `text`                                                      |
| the call for an escape sequence | [vtutil's protocols](https://github.com/asekii-org/vtutil/blob/main/guides/protocols.md) |

Test code that writes to a terminal without a window:

```crystal
term = Tesserula::Terminal.new(20, 3)
term.write("ok\n")
term.row_text(0) # => "ok"
```

## Working on it

### Layout

| Path                      | Holds                                              |
|---------------------------|----------------------------------------------------|
| `src/tesserula/base.cr`   | includes vtutil's types in `Tesserula`             |
| `src/tesserula/view/`     | selection, search, copy mode, scrolling of `View`  |
| `src/tesserula/grid/`     | surface, regions, events, actions, embeds          |
| `src/tesserula/render.cr` | names gridutil's renderer `Tesserula::Render`      |
| `src/tesserula/window/`   | `Window#serve`, notifications, recolored pointers  |
| `src/tesserula/program/`  | `Program`, `PTY`, resume records and rules         |
| `src/tesserula/vt/`       | `VT::Runner` and the panes of tmux in control mode |

`grid/` must not require `view.cr`. `vt.cr` requires only vtutil;
only `vt/runner.cr` and `vt/runner/` require the grid and `program/`.

### Rules

- What concerns the terminal, the emulator or a protocol is changed in vtutil,
  with its spec and guide there. Release vtutil first, then raise its version
  in `shard.yml`.
- How glyphs, passes and custom shaders draw, and `Style`, `Theme`, `Font` and
  `Image`, are changed in [gridutil](https://github.com/asekii-org/gridutil), with
  its specs there. Release gridutil first, then raise its version in `shard.yml`.
- Write a region's cells through `Canvas#set`, `#row`, `#fill` or `#clear`, never
  through `#cells`: rows not stamped as written are not drawn again.
- A view draws in `Surface#before_frame`, rows with `RowFlags::Dirty` only. What
  changes without the terminal changing needs `redraw`, or a flag checked in
  `View#draw`.
- What a terminal wants from its host is an event, in vtutil's `term/events.cr`:
  add it to `AnyEvent` there, handle it here in `View#heard` or `Window#serve`, and list it in
  `guides/host.md`.
- Every guide starts with front matter: `title`, `description` and `tags`.
- Only the thread of `Window#run` talks to the compositor: wrap calls of
  `@native` in hooks with `here { }`.
- A commented `private def` inside a `record ... do` block breaks `crystal docs`
  (a compiler bug). Reopen the `struct` after the `record` instead.

### Checks

```sh
crystal spec                              # all; spec/live needs sway
crystal spec spec/view_spec.cr            # the view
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
- `shard.override.yml` (not in git) points dependencies at local checkouts.

The grid layer was copied from asekii; fixes do not flow between them by
themselves.
