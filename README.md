# tesserula

An embeddable terminal for Crystal, drawn on the GPU and driven by method
calls. What a terminal program does with escape sequences is a typed API here:
colors and attributes, the cursor and editing, margins, pages, the alternate
screen, history, hyperlinks, text sizing, images and animation, vector glyphs,
smooth scrolling, and what goes to the host, such as titles and notifications.
There is no parser and no PTY.

## Installation

```yaml
dependencies:
  tesserula:
    github: asekii-org/tesserula
```

It needs Linux, Crystal 1.22 or later, the development files of EGL, FreeType,
HarfBuzz and Fontconfig, and the Slang compiler `slangc` on `PATH` or named in
`SLANGC` when an app is built. `tesserula/window` also needs those of Wayland
and xkbcommon.

| Require              | Gives                                                                        |
|----------------------|------------------------------------------------------------------------------|
| `tesserula`          | `Terminal`, `Terminal::View` and the grid with its embeds                    |
| `tesserula/term`     | only `Terminal`, the screen without drawing                                  |
| `tesserula/window`   | `Window`, a Wayland window showing a surface                                 |

## Usage

```crystal
require "tesserula"
require "tesserula/window"

surface = Tesserula::Grid::Surface.new
view = Tesserula::Terminal::View.new(surface.root)
term = view.terminal

term.update do
  term.write("error", Tesserula::Terminal::Pen.new(fg: "tomato", bold: true))
  term.write(" in ")
  term.link("file:///tmp/app.cr") { |t| t.write("app.cr") }
  term.write("\n")
  term.place_image(Tesserula::Terminal::Image.read("plot.png"), cols: 30)
end

surface.root.on(Tesserula::Grid::Event::Text) { |ev| term.write(ev.text) }
surface.root.focus
window = Tesserula::Window.new(surface, title: "demo")
window.serve(view) # title, notifications, links, window actions and size
window.run
```

`crystal run examples/tour.cr` shows most of it.

### In an app of your own

`Grid::GLEmbed` draws a surface into a framebuffer of your GL context and
`Grid::BufferEmbed` into dma-bufs, which can be read as pixels. Both take your
app's input:

```crystal
embed = Tesserula::Grid::BufferEmbed.new(surface, Tesserula::Grid::Font.new("monospace", 12.0))
embed.on_frame do |frame|
  show(embed.pixels(frame), frame.width, frame.height)
  embed.recycle(frame)
end
embed.resize(800, 480)
embed.update # after input, `on_wake` or `timeout`
```

A view fills any region, so several terminals fit on one surface.

## Selecting, searching and copy mode

A view selects text with the mouse: by characters, words (double click), lines
(triple click) or a block (alt). `View#on_selection` hears of it,
`copy_on_select` copies it at once and `selectable = false` leaves the mouse to
your app.

The wheel scrolls the history by `wheel_rows` (3) a notch, a touchpad by pixels
(`smooth_scroll`). Typing and pasting show the screen again (`follow_input`).
`scroll_history = false` leaves scrolling to your app.

| Action                | Default keys       |                                                        |
|-----------------------|--------------------|--------------------------------------------------------|
| `terminal.copy`       | `ctrl+shift+c`     | copies the selection                                   |
| `terminal.paste`      | `ctrl+shift+v`     | pastes; the region gets `Grid::Event::Paste`           |
| `terminal.select_all` | `ctrl+shift+a`     | selects the history and the screen                     |
| `terminal.search`     | `ctrl+shift+f`     | opens the search prompt: Return, Up, Down, Escape      |
| `terminal.copy_mode`  | `ctrl+shift+space` | moves a cursor with vi's keys: `v` `V` `y` `/` `?` `n` |

A key you bind on the surface before making the view keeps its binding. While
the prompt or copy mode is open, keys and text do not reach your handlers.

The same without a view or keys:

```crystal
term.select(0, 0, :words)
term.extend_selection(10, 2)
term.selected_text
term.search("error") # from the bottom up; or a Regex
term.search_next
term.start_copy_mode
term.move_copy_cursor(:word_next, 2)
term.select_from_copy_cursor(:lines)
```

## From escape sequences to calls

Positions count from 0, x before y.

| Escape sequences                           | Here                                                                             |
|--------------------------------------------|----------------------------------------------------------------------------------|
| text, C0 controls                          | `write`, `repeat`                                                                |
| SGR, XTPUSHSGR                             | `Pen`, `pen=`, `with_pen`, `push_pen`, `pop_pen`                                 |
| CUP, CUU, CUD, CUF, CUB, CNL, CPL, HPA, VPA | `move_to`, `cursor_up`, …, `next_line`, `previous_line`, `column=`, `row=`      |
| IND, RI, NEL, DECBI, DECFI                 | `index`, `reverse_index`, `newline`, `back_index`, `forward_index`               |
| HT, CBT, HTS, TBC, DECST8C                 | `tab`, `back_tab`, `set_tab`, `clear_tab`, `clear_tabs`, `reset_tabs`            |
| DECSC, DECRC, DECSCUSR                     | `save_cursor`, `restore_cursor`, `cursor_style=`                                 |
| ICH, DCH, ECH, IL, DL, DECIC, DECDC        | `insert_chars`, `delete_chars`, `erase_chars`, `insert_lines`, …                 |
| EL, ED, DECSEL, DECSED, DECSCA             | `erase_line`, `erase_display`, `scroll_out`, `clear_history`, `protected=`       |
| SU, SD, SL, SR, DECSTBM, DECSLRM           | `scroll_up`, …, `set_margins`, `set_side_margins`                                |
| DECFRA, DECERA, DECCRA, DECCARA, DECRARA   | `fill_rect`, `erase_rect`, `copy_rect`, `change_attributes`, `reverse_attributes` |
| DECDWL, DECDHL                             | `line_size=`                                                                     |
| SCS, SO, SI, SS2, SS3                      | `designate`, `invoke`, `single_shift`                                            |
| SM, RM, DECSET, DECRST                     | `set_mode`, `mode?`                                                              |
| XTSAVE, XTRESTORE                          | `save_modes`, `restore_modes`                                                    |
| modes 1049, 47, 1047                       | `alternate_screen=`, `switch_screen`                                             |
| NP, PP, PPA, PPR, PPB, DECSSDT, DECSASD    | `go_to_page`, `show_page`, `status_line=`, `write_status`                        |
| mode 2026                                  | `update`                                                                         |
| RIS, DECSTR                                | `reset`, `soft_reset`                                                            |
| OSC 8                                      | `link`, `link=`, `View#on_link`                                                  |
| OSC 66                                     | `write_sized`                                                                    |
| kitty graphics, sixel, OSC 1337 `File`     | `Image`, `place_image` (also `relative_to:` another), `inline_image`, `write_image` |
| glyph protocol (APC 25a1)                  | `Glyph`, `register_glyph`                                                        |
| OSC 2254                                   | `smooth_region`                                                                  |
| kitty multiple cursors                     | `add_cursor`, `remove_cursor`, `clear_cursors`                                   |
| OSC 4, 5, 10-14, 17, 19, 21, 104…                  | `colors`                                                                         |
| OSC 52, 5522                               | `copy`, `read_clipboard`, `clipboard_types`                                      |
| OSC 3008                                   | `start_context`, `end_context`, `in_context`, `scroll_to_context`                |
| OSC 133, 633, SetMark                      | `mark_prompt`, `mark_output`, `mark_command_finished`, `set_mark`                |
| OSC 0, 1, 2, 7, 9, 22, 99, 777, 1337, 7501, XTWINOPS, DECLL, DECSWBV, BEL | `title=`, `working_directory=`, `notify`, `report_status`, `pointer_shape=`, `window_action`, `leds=`, `bell_volume=`, `bell`, … |

What a call asks of the host arrives as an event. `Window#serve` acts on the
title, notifications, clicked links, window actions, attention and size; the
view on the clipboard, the pointer and, with `visual_bell`, the bell. The rest is
for your app to show: the badge, LEDs, program statuses, user variables, marks
and contexts. Without a `Window`, all but the view's are:

```crystal
term.on(Tesserula::Terminal::Event::Title) { |ev| my_title = ev.text }
term.on(Tesserula::Terminal::Event::Badge) { |ev| my_badge = ev.format }
```

An embed shares clipboard data other than text once it has
`Grid::Embed#on_clipboard`.

Notifications tell what the user does with them, and the clipboard holds data of
any type:

```crystal
note = term.notify("Build failed", "3 errors", urgency: :critical, buttons: ["Show", "Retry"])
note.on_activate { |button| retry if button == 1 }

term.copy({"text/html" => "<b>42</b>", "text/plain" => "42"})
term.read_clipboard("image/png") { |png| show(png) if png }
```

These have no call:

- Reports (DSR, DA, DECRQM, XTGETTCAP, …): read `cursor`, `size`, `cell`,
  `mode?`, `colors` and the other getters.
- Keyboard, mouse, paste and focus encodings: the region gets typed events
  (`Grid::Event::Input`, `Text`, `Paste`, `Press`, `Scroll`, …).
- Drag and drop, activation tokens and theme changes: `Grid::Surface` has them.
- Control of right-to-left layout (mode 2501, BDSM).
- Soft fonts (DECDLD): `register_glyph`. ReGIS and Tektronix drawing:
  `place_image`. Printing (MC): print `text`.
- Saving some attributes or one title only (XTPUSHSGR and XTWINOPS 22 with
  parameters): use `Pen#with`, `title` and `icon_title`.
- Kitty image ids, numbers, chunks and quotas: you hold the `Image` and the
  `Placement`.
- Scroll speed (DECSCLM, DECSSCLS): `smooth_region` scrolls as fast as you call
  it.
- What only a byte stream needs: conformance levels (DECSCL), 8-bit controls and
  GR character sets, VT52 mode, user-defined keys (DECUDK), checksums, program
  resume, tmux control mode and file transfer.

## Differences from a terminal

- `"\n"` also returns to the first column. `set_mode(:newline, false)` moves
  straight down.
- Images show over the text unless `layer:` says otherwise.
- Make one `Window` per process: several fight over the one connection to the
  compositor. Several terminals fit in one window.
- Call a terminal only on the thread that runs its surface; from others, go
  through `Grid::Surface#update`.

## Development

`crystal spec` runs the specs. They draw on the GPU and need EGL with dma-buf
export, and a color emoji font. `spec/live` uses a terminal in a real window, in
a headless [sway](https://swaywm.org) with a virtual keyboard and pointer; it is
skipped without sway, and `TESSERULA_SHOTS=DIR` saves a screenshot per example.
`crystal run --release bench/frames.cr` times frames. `shard.override.yml` can point the dependencies at local checkouts.

The render and grid layers were copied from asekii, the base types and the
screen model from termutil.
