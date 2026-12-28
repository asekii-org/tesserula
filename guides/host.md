---
title: The host
description: Handle what a terminal asks for, such as its title, notifications, clipboard, pointer and marks.
tags: [events, notifications, clipboard, marks]
---

# The host

What a terminal asks of the program around it arrives as an event:

```crystal
handler = term.on(Tesserula::Terminal::Event::Title) { |ev| puts ev.text }
term.off(handler)
term.on_event { |ev| p ev } # all of them
```

## Who acts on what

| Asked with                                                                                        | Acted on by                                |
|---------------------------------------------------------------------------------------------------|--------------------------------------------|
| `copy`, `read_clipboard`, `pointer_shape=`, `input_method=`, `bell`                               | the view (bell: `visual_bell`)             |
| `badge=`, the progress of `report_status`, `Remote` and `Elevate` contexts                        | the view draws them; the events still come |
| `title=`, `app_id=`, `notify`, links, `window_action`, `request_attention`, `request_size`        | `Window#serve`                             |
| `leds=`, `report_status`, `set_user_var`, `working_directory=`, `icon_title=`, marks and contexts | your app                                   |

```crystal
window.serve(view)
window.serve(view, notifications: false, links: false) # the rest only
```

Call `serve` once per view. Wayland lets no program move or lower its window, and
the compositor decides whether a window may come to the front or change its size.

## Notifications

```crystal
note = term.notify("Build failed", "3 errors", id: "build", urgency: :critical, buttons: ["Show", "Retry"])
note.on_activate { |button| puts button ? note.buttons[button] : "the notification" }
note.on_close { puts "gone" }
note.close
```

A new one with the same `id` replaces the one on the desktop. `occasion:
:unfocused` shows it only while the window lacks the focus. The window shows them
with `notify-send` (libnotify 0.8 or later).

A click brings the window to the front unless `focus?` is false; `app_icon`
goes to the desktop as the icon and the notification's own icon as its image.
A host of your own calls `Notification#activated` and `#closed!`.

## Clipboard

```crystal
term.copy("text")
term.copy("selected", :primary)
term.copy({"text/html" => "<b>42</b>", "text/plain" => "42"})

term.clipboard_types { |types| p types }
term.read_clipboard("image/png") do |png|
  term.place_image(Tesserula::Terminal::Image.decode(png)) if png
end
```

`Surface` has the same without a terminal, and drag and drop: `start_drag`,
`offer_drag`, `Event::DropOffered`.

## Pointer

```crystal
term.pointer_shape = :wait
term.colors.pointer_foreground = "red"
```

## Marks

Mark prompts and commands to jump between them and read their output:

```crystal
term.mark_prompt
term.write("$ ls\n")
term.mark_output("ls")
term.write("a  b\n")
term.mark_command_finished(0)

term.last_command_output # => "a  b"
term.scroll_to_prompt(-1)
term.set_mark            # a place to come back to with scroll_to_mark
```

## Contexts

Say where output comes from, such as another machine or user:

```crystal
remote = Tesserula::Terminal::Context.new(:remote, hostname: "example.org", user: "root")
term.in_context(remote) { |t| t.write("...\n") }
term.contexts # the open ones
```

## Program status

```crystal
term.report_status(:working, progress: 40, title: "Compiling")
term.clear_status
```
