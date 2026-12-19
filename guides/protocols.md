# Protocols

Every feature of the escape sequences below is a method of `Terminal`, unless it
says otherwise. Positions count from 0, *x* before *y*, where the sequences count
from 1, row first.

| Escape sequences                                                          | Here                                                                                                                             |
|---------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------|
| text, C0 controls                                                         | `write`, `write_ascii`, `repeat`                                                                                                 |
| SGR, XTPUSHSGR, XTPOPSGR                                                  | `Pen`, `pen=`, `with_pen`, `push_pen` (also `PenParts`), `pop_pen`                                                               |
| CUP, CUU, CUD, CUF, CUB, CNL, CPL, HPA, VPA                               | `move_to`, `cursor_up`, …, `next_line`, `previous_line`, `column=`, `row=`                                                       |
| IND, RI, NEL, DECBI, DECFI                                                | `index`, `reverse_index`, `newline`, `back_index`, `forward_index`                                                               |
| HT, CBT, HTS, TBC, DECST8C                                                | `tab`, `back_tab`, `set_tab`, `clear_tab`, `clear_tabs`, `reset_tabs`                                                            |
| DECSC, DECRC, DECSCUSR                                                    | `save_cursor`, `restore_cursor`, `cursor_style=`                                                                                 |
| ICH, DCH, ECH, IL, DL, DECIC, DECDC                                       | `insert_chars`, `delete_chars`, `erase_chars`, `insert_lines`, …                                                                 |
| EL, ED, DECSEL, DECSED, DECSCA                                            | `erase_line`, `erase_display`, `scroll_out`, `clear_history`, `protected=`                                                       |
| SU, SD, SL, SR, DECSTBM, DECSLRM                                          | `scroll_up`, …, `set_margins`, `set_side_margins`                                                                                |
| DECFRA, DECERA, DECCRA, DECCARA, DECRARA                                  | `fill_rect`, `erase_rect`, `copy_rect`, `change_attributes`, `reverse_attributes`                                                |
| DECDWL, DECDHL                                                            | `line_size=`                                                                                                                     |
| SCS, SO, SI, SS2, SS3, DECCIR, DECRSPS                                    | `designate`, `invoke`, `single_shift`, `charsets`, `charsets=`                                                                   |
| SM, RM, DECSET, DECRST                                                    | `set_mode`, `mode?`                                                                                                              |
| XTSAVE, XTRESTORE                                                         | `save_modes`, `restore_modes`                                                                                                    |
| modes 1049, 47, 1047                                                      | `alternate_screen=`, `switch_screen`                                                                                             |
| NP, PP, PPA, PPR, PPB, DECSSDT, DECSASD                                   | `go_to_page`, `show_page`, `status_line=`, `on_status_line=`, `write_status`                                                     |
| mode 2026                                                                 | `update`, `begin_update`, `end_update`                                                                                           |
| RIS, DECSTR                                                               | `reset`, `soft_reset`                                                                                                            |
| OSC 8                                                                     | `link`, `link=`, `View#on_link`                                                                                                  |
| OSC 66                                                                    | `write_sized`                                                                                                                    |
| kitty graphics, sixel, OSC 1337 `File`                                    | `Image`, `place_image` (also `relative_to:` another), `inline_image`, `write_image`                                              |
| kitty image ids, numbers, placement ids, virtual placements               | `image_store`: `store`, `place`, `place_virtual`, `placement?`, `virtual?`, `remove`, `release`                                  |
| glyph protocol (APC 25a1)                                                 | `Glyph`, `Glyph.parse`, `register_glyph`                                                                                         |
| OSC 2254                                                                  | `smooth_region` (also `id:`), `smooth_region?`, `SmoothRegion#kept_before`, `#kept_after`                                        |
| kitty multiple cursors                                                    | `add_cursor`, `remove_cursor`, `clear_cursors`                                                                                   |
| OSC 4, 5, 10-14, 17, 19, 21, 104…                                         | `colors`                                                                                                                         |
| XTPUSHCOLORS, XTPOPCOLORS, XTREPORTCOLORS                                 | `colors.push`, `colors.pop`, `colors.saved_top`, `colors.saved_count`                                                            |
| OSC 52, 5522                                                              | `copy`, `read_clipboard`, `clipboard_types`                                                                                      |
| OSC 3008                                                                  | `start_context`, `end_context`, `in_context`, `scroll_to_context`                                                                |
| OSC 133, 633, SetMark                                                     | `mark_prompt`, `mark_output`, `mark_command_finished`, `set_mark`                                                                |
| OSC 0, 1, 2, 7, 9, 22, 99, 777, 1337, 7501, XTWINOPS, DECLL, DECSWBV, BEL | `title=`, `working_directory=`, `notify`, `report_status`, `pointer_shape=`, `window_action`, `leds=`, `bell_volume=`, `bell`, … |
| XTWINOPS 22, 23                                                           | `push_title`, `pop_title` (also one of the two)                                                                                  |

## Without a call

- Reports (DSR, DA, DECRQM, XTGETTCAP, …): read `cursor`, `size`, `cell`,
  `mode?`, `wrap_pending?`, `history_limit`, `colors` and the other getters.
- Keyboard, mouse, paste and focus encodings: the region gets typed events
  (`Grid::Event::Input`, `Text`, `Paste`, `Press`, `Scroll`, …).
- Drag and drop, activation tokens and theme changes: `Grid::Surface` has them.
- Control of right-to-left layout (mode 2501, BDSM).
- Soft fonts (DECDLD): `register_glyph`. ReGIS and Tektronix drawing:
  `place_image`. Printing (MC): print `text`.
- Kitty chunks and quotas: you hold the whole `Image`.
- Scroll speed (DECSCLM, DECSSCLS): `smooth_region` scrolls as fast as you call
  it.
- What only a byte stream needs: conformance levels (DECSCL), 8-bit controls and
  GR character sets, VT52 mode, user-defined keys (DECUDK), checksums, tmux
  control mode and file transfer.
- Program resume (OSC 7577): `Tesserula::Resume::Records#report` takes what a
  program reported, once its signature is checked; see
  [Programs](programs.md).

The `tesserula-vt` shard reads the
escape sequences of a program and makes these calls.

## Differences from a terminal

- `"\n"` also returns to the first column, which for programs the PTY does.
  `set_mode(:newline, false)` moves straight down.
- Images show over the text unless `layer:` says otherwise.
- `soft_reset` leaves wrapping on, where DECSTR turns it off.
- Escape sequences in text given to `write` are not read.
