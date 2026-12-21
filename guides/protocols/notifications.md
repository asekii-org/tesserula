# Notifications

Programs show desktop notifications. The call is a method of `Terminal`.

| Sequence           | Form                                          | Call                                  |
|--------------------|-----------------------------------------------|---------------------------------------|
| OSC 9 (iTerm2)     | `OSC 9 ; BODY ST`                             | `notify("", body)`                    |
| OSC 777            | `OSC 777 ; notify ; TITLE ; BODY ST`          | `notify(title, body)`                 |
| OSC 99 (kitty)     | `OSC 99 ; i=ID:p=title:u=2:o=unfocused ; TEXT ST` | `notify(title, body, id:, urgency:, occasion:)` |

```crystal
note = term.notify("Build failed", "3 errors", id: "build", urgency: :critical,
  occasion: :unfocused, buttons: ["Show", "Retry"], timeout: 10.seconds)
note.on_activate { |button| puts button ? note.buttons[button] : "the notification" }
note.on_close { puts "gone" }
note.close
```

- *id* replaces the last notification of that id. *icon*, *image* and *sound*
  have no sequence.
- OSC 99 `u` is 0 `Low`, 1 `Normal`, 2 `Critical`; `o` is `always`,
  `unfocused` or `invisible` (`Occasion::Hidden`). Title and body parts sent in
  chunks (`d=0`) are joined by `tesserula/vt`.
- OSC 9 with a number first is a ConEmu command, not a notification: see
  [Program status](program_status.md) and [Working
  directory](working_directory.md).
- `notify` emits `Event::Notification`; `Window#serve` shows it with
  `notify-send` unless you pass `notifications: false`. A host of your own calls
  `Notification#activated` and `#closed!`. See [The host](../host.md).

Back to [Protocols](../protocols.md).
