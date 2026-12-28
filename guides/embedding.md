---
title: Embedding
description: Host a surface in your own window and loop, through an OpenGL framebuffer or dma-bufs.
tags: [embedding, opengl, dma-buf, input]
---

# Embedding

`Window` is one host for a surface. With an embed, your app is the host: it owns
the window, the loop and the input.

| Embed         | Draws into                           | For                              |
|---------------|--------------------------------------|----------------------------------|
| `GLEmbed`     | a framebuffer of your OpenGL context | games, editors, GL toolkits      |
| `BufferEmbed` | dma-bufs, readable as pixels         | Wayland, Vulkan, everything else |

## In an OpenGL app

The context must be OpenGL 4.3 core or later, and current around `new`, `draw`
and `close`.

```crystal
def run_gl(surface : Tesserula::Grid::Surface, framebuffer : UInt32)
  embed = Tesserula::Grid::GLEmbed.new(surface) # finds GL functions through EGL
  embed.resize(1280, 720, scale: 1.0)           # device pixels
  embed.draw(framebuffer)
  embed.close
end
```

Without EGL, pass a block that returns the address of a GL function by name.
`draw(framebuffer, age)` draws only what changed when the framebuffer holds the
frame from *age* draws ago, and returns the rectangles that did. It changes GL
state: set yours again afterwards.

## With buffers

```crystal
def run_buffers(surface : Tesserula::Grid::Surface)
  embed = Tesserula::Grid::BufferEmbed.new(surface, Tesserula::Grid::Font.new("monospace", 12.0))
  embed.on_frame do |frame|
    pixels = embed.pixels(frame) # or show frame.planes without a copy
    puts "#{frame.width} x #{frame.height}, #{pixels.size} bytes"
    embed.recycle(frame)
  end
  embed.resize(800, 480)
  embed.update
  embed.close
end
```

Give each frame back with `recycle` once it is off the screen; the embed has
three buffers and waits when all are out.

`crystal run examples/terminal-browser.cr` is a whole host: a shell in a browser
tab, with input, clipboard, damage and a loop.
`crystal run examples/terminal-in-terminal.cr` does the same inside a terminal with
kitty graphics, such as kitty, konsole or `examples/shell.cr`.

## When to draw

`on_wake` fires, from any thread, when there is something to draw; `timeout` is
how many milliseconds may pass without it, nil for as long as you like. A loop
waits for its own events, the wake or the timeout, feeds input, then calls `draw`
or `update`. Input does not fire `on_wake`, so draw or update after feeding it.

## Input

```crystal
def feed(embed : Tesserula::Grid::Embed)
  embed.active = true # the window has the focus
  embed.key(Tesserula::KeyEvent.new(Tesserula::Key::Return))
  embed.text("typed")
  embed.motion(120.0, 40.0) # pixels
  embed.press(120.0, 40.0, 1)
  embed.release(120.0, 40.0, 1)
  embed.scroll(120.0, 40.0, 0.0, -1.0)
end
```

For input methods, feed `preedit` and place their window at `cursor_rect`.

## What the surface wants back

```crystal
def serve(embed : Tesserula::Grid::Embed)
  embed.on_pointer { |shape| puts shape.css }
  embed.on_copy { |text| puts text }
  embed.on_paste { embed.paste("the clipboard's text") }
  embed.on_select { |text| puts text }
end
```

With these only text is shared. `on_clipboard` adds other types:

```crystal
def share(embed : Tesserula::Grid::Embed, held : Hash(String, Bytes))
  embed.on_clipboard(
    ->(data : Hash(String, Bytes), primary : Bool) { held.merge!(data) unless primary; nil },
    ->(mime : String, primary : Bool, reply : Bytes? -> Nil) { reply.call(held[mime]?) },
    ->(primary : Bool, reply : Array(String) -> Nil) { reply.call(held.keys) })
end
```

`on_drop`, `on_drag` and `on_offer_drag` are for drag and drop,
`on_pointer_colors` for a recolored pointer. The terminal's own requests, such as
its title, are events: see [The host](host.md).
