---
title: The view
description: Select, search, copy, scroll and follow links in a terminal, and set how it looks.
tags: [view, selection, search, copy-mode, scroll, links]
---

# The view

`View` draws a terminal in a region and handles what a user does with
the text: selecting, searching, scrolling, clicking links. Other input goes to
the region's handlers.

## Shortcuts

| Action                      | Default keys       | Does                                           |
|-----------------------------|--------------------|------------------------------------------------|
| `terminal.copy`             | `ctrl+shift+c`     | copies the selection                           |
| `terminal.paste`            | `ctrl+shift+v`     | pastes: the region gets `Event::Paste`         |
| `terminal.select_all`       | `ctrl+shift+a`     | selects the history and the screen             |
| `terminal.search`           | `ctrl+shift+f`     | opens the search prompt                        |
| `terminal.copy_mode`        | `ctrl+shift+space` | selects with the keyboard                      |
| `terminal.hints`            | `ctrl+shift+e`     | labels links, paths and hashes to open or copy |
| `terminal.scroll_line_up`   | `ctrl+shift+up`    | scrolls the history up a line                  |
| `terminal.scroll_line_down` | `ctrl+shift+down`  | scrolls down a line                            |
| `terminal.scroll_page_up`   | `shift+page_up`    | scrolls the history up a page                  |
| `terminal.scroll_page_down` | `shift+page_down`  | scrolls down a page                            |
| `terminal.scroll_top`       | `ctrl+shift+home`  | scrolls to the top of the history              |
| `terminal.scroll_bottom`    | `ctrl+shift+end`   | scrolls to the bottom                          |
| `terminal.previous_prompt`  | `ctrl+shift+z`     | scrolls to the prompt above                    |
| `terminal.next_prompt`      | `ctrl+shift+x`     | scrolls to the prompt below                    |
| `terminal.previous_mark`    | `ctrl+shift+k`     | scrolls to the mark above                      |
| `terminal.next_mark`        | `ctrl+shift+j`     | scrolls to the mark below                      |
| `terminal.copy_last_output` | `ctrl+shift+g`     | copies what the last command printed           |

Keys you bound on the surface before making the view stay yours. Run an action
with `surface.perform("terminal.copy")`, or on one view with
`view.run("scroll_page_up", 2)`. The four `scroll_line` and `scroll_page`
actions take a `count`.

## Selection

Drag selects characters, a double click words, a triple click lines, alt+drag a
block. Held past an edge, a drag scrolls on. A selection goes once its text
changes.

```crystal
view.on_selection { |text| puts text }
view.copy_on_select = true
view.selectable = false # leaves the mouse to your app
```

From code, also without a view:

```crystal
term.select(0, 0)
term.extend_selection(10, 2)
term.selected_text
term.clear_selection
```

## Search

In the prompt, Return and Up go to the match above, shift+Return and Down to the
one below, Escape ends it. Lowercase queries ignore case.

```crystal
term.search("error") # from the bottom up; a Regex works too
term.search_next
term.clear_search
```

## Copy mode

| Keys                                 | Do                                      |
|--------------------------------------|-----------------------------------------|
| `h` `j` `k` `l`, arrows, `w` `b` `e` | move; a count before repeats: `5j`      |
| `0` `^` `$`, `gg` `G`, `H` `M` `L`   | go to ends of the row, text and view    |
| `ctrl+u` `ctrl+d` `ctrl+b` `ctrl+f`  | move by half and whole views            |
| `[` `]`                              | go to prompts (see [The host](host.md)) |
| `v` `V` `ctrl+v`                     | select characters, lines, a block       |
| `/` `?`, `n` `N`                     | search down and up, next and previous   |
| `y`, Return                          | copy and leave                          |
| Escape, `q`                          | drop the selection or leave; leave      |

`term.start_copy_mode`, `move_copy_cursor` and `select_from_copy_cursor` do the
same from code. While the prompt or copy mode is open, keys and text do not reach
your handlers.

## Hints

`terminal.hints` (or `view.start_hints`) labels the hyperlinks, URLs, IP
addresses, paths (with a `:line:column`) and git hashes on the screen, the nearest the bottom first. Typing a label opens
its link through `on_link`, or copies the text; in capitals it copies. Escape
ends it, Backspace takes back a key. `view.hints` lists what shows.

## Scrolling

```crystal
view.wheel_rows = 5          # rows a notch, 3 by default
view.smooth_scroll = false   # whole rows on a touchpad
view.follow_input = false    # typing leaves the view where it is
view.scroll_history = false  # your app scrolls
term.scroll_view(10)         # into the history
term.scroll_to_bottom
```

## Links

```crystal
view.on_link { |link| puts link.uri }
view.link_at(3, 0)
view.url_at(3, 0)  # a plain URL in the text there
```

A click opens a hyperlink (OSC 8), a click with Ctrl also a plain URL in the
text: a scheme and `//`, `mailto:` or `www.` (which gains `https://`).
`Window#serve` opens them in the desktop's program. While a handler takes
links, the link under the pointer is underlined (twice where it already is)
and the pointer is a hand, over plain URLs while Ctrl is held.

## Badge

`term.badge = "\\(user.branch)"` shows the badge, its variables filled in,
faint over the top right; see [User variables and badge](https://github.com/asekii-org/vtutil/blob/main/guides/protocols/user_vars.md).

## Progress

The progress a program reports (`report_status`, OSC 7501 or OSC 9;4) shows as a
line along the top; see [Program status](https://github.com/asekii-org/vtutil/blob/main/guides/protocols/program_status.md).

## Remote and root output

Rows output over ssh or with sudo, as programs mark them (OSC 3008), get a
blue or red tint; see [Contexts](https://github.com/asekii-org/vtutil/blob/main/guides/protocols/contexts.md).

## Looks

The theme has the colors, the cursor and the contrast text keeps:

```crystal
surface.theme = Tesserula::Grid::Theme.new(
  foreground: "#c8c8d0", background: "#16161c", cursor: "orange",
  opacity: 0.9, cursor_shape: :bar, cursor_blink: true, minimum_contrast: 3.0)
view.visual_bell = true
view.blink = false        # SGR 5 text shows steadily
view.flash                # flashes as the bell does
view.dim_inactive = 0.3   # text fades a third of the way while unfocused
```

The font belongs to the window or embed:

```crystal
font = Tesserula::Grid::Font.new("JetBrains Mono", 12.0, features: ["-liga"], line_height: 1.1)
Tesserula::Window.new(surface, title: "demo", font: font)
```

A window zooms with ctrl+plus, ctrl+minus and ctrl+0.

## Size

The terminal takes the size of the region. `on_resize` takes it instead, for a
terminal that mirrors one of another size; the region shows as much as fits:

```crystal
view.on_resize { |cols, rows| tell_the_other_side(cols, rows) }
```

`view.region = other` moves the view to another region of the surface, such as
one a rebuilt layout made; `on_region` tells, and `VT::Runner` follows by
itself.
