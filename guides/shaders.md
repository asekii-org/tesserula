---
title: Custom shaders
description: Draw screen filters, backgrounds and effects over a window with Slang shaders, as in kitty.
tags: [shaders, slang, animation, kitty]
---

# Custom shaders

Custom shaders draw over the finished picture of a window: a screen filter, an
animated background, an effect on the cursor, a click or the bell. The files
are written as for [kitty](https://sw.kovidgoyal.net/kitty/custom-shaders/), in
[Slang](https://shader-slang.org), and most of kitty's run unchanged.

```crystal
window.shaders = [Tesserula::Render::ShaderPipeline.load("vignette")]
window.shaders = [] of Tesserula::Render::ShaderPipeline # off again
```

`load` takes a path or a name. A name is looked up in
`$XDG_CONFIG_HOME/tesserula/shaders` (`~/.config/tesserula/shaders`), or in the
directories you pass, first as `NAME.pipeline`, then as `NAME.slang`. It
compiles with `slangc` and keeps the result in `~/.cache/tesserula/shaders`, so
call it before the window shows. It raises `ShaderPipeline::Error` for a mistake in
a file, or without `slangc`. Several pipelines run in order.

`slangc` is the one `SLANGC` names, one beside your program, the one a build
downloaded, or one on `PATH`. A running program never downloads it, so ship it with
an app that loads custom shaders. This puts it and its libraries into `dist/bin`
and `dist/lib`, for a program in `dist/bin`:

```sh
crystal run lib/gfxutil/tools/slangc.cr -- dist
```

Shaders that belong to your app need none of this when they are compiled with it.
The path is relative to the source file:

```crystal
window.shaders = [Tesserula::Render::ShaderPipeline.embed("shaders/vignette.slang")]
```

An app that embeds a surface sets `Embed#shaders=` instead.

## A shader

`~/.config/tesserula/shaders/vignette.slang`:

```hlsl
import kitty_custom_shader_types;

static const float STRENGTH = 0.6;

public float4 fragment_main(float4 color, KittyTextures t, KittyCustomShaderData d) {
    float edge = distance(t.pos, float2(0.5, 0.5));
    return float4(color.rgb * (1.0 - STRENGTH * edge * edge), color.a);
}
```

- `color` is the pixel so far, linear RGB with straight alpha; return the same.
- Positions go from 0 to 1 with the origin at the bottom left.
- `t.backbuffer.Sample(pos)` reads another pixel of the picture. It returns
  linear RGB multiplied by alpha.
- `t.animation_progress` goes from 0 to 1 while an animation runs.
- `d` holds the state of the window: `mouse_pos`, `viewport_size_pixels`,
  `cursor_trail_corners_x`, `timestamp_seconds`, `background` and more.

## A pipeline

A `.pipeline` file combines shaders and says when they run.
`~/.config/tesserula/shaders/flash.pipeline`:

```
# Darkens the edges, more so for a moment at each bell.
startgroup
shaders vignette
endgroup

startgroup
animation_start bell-in-window
animation_duration 300
var float STRENGTH = 1.5
shaders vignette
endgroup
```

| Directive                                                 | Does                                                             |
|-----------------------------------------------------------|------------------------------------------------------------------|
| `startgroup`, `endgroup`                                  | hold shaders that run together, each on the last's output        |
| `shaders NAME...`                                         | the shaders of the group                                         |
| `var TYPE NAME = VALUE`                                   | sets a `static const` of the shaders                             |
| `animation_start EVENT \| EVENT`                          | runs the group from an event on                                  |
| `animation_stop EVENT`                                    | ends it at an event; `never` keeps it running                    |
| `animation_toggle EVENT`                                  | starts and ends it with the same event                           |
| `animation_duration MS`                                   | how long progress takes from 0 to 1                              |
| `animation_step MS`                                       | time between frames, 50 by default; 0 draws no frames of its own |
| `animation_loops`, `animation_curve`, `animation_reverse` | repeat, ease and turn back progress                              |
| `attach`                                                  | shares the animation of the group before                         |
| `viewport_pos`, `viewport_size`                           | draw to a part of the output                                     |
| `textures a b persist`                                    | extra textures; `persist` keeps its content between frames       |
| `output_texture NAME`                                     | draws to such a texture instead of the screen                    |

A group without `animation_start` always runs.

## Events

| Event                                             | Comes when                             |
|---------------------------------------------------|----------------------------------------|
| `pointer-left-button-press`                       | the left button goes down              |
| `os-window-focus-in`, `os-window-focus-out`       | the window gets or loses the keyboard  |
| `window-focus-in`, `window-focus-out`             | the same, one window has one terminal  |
| `bell-in-window`                                  | a terminal rings, `bell`               |
| `user-activity`, `user-idle`                      | input comes, or none for 15 s          |
| `cursor-trail-move`, `cursor-trail-stop`          | the cursor moves, its trail arrives    |
| `command-start`, `command-finish`                 | `mark_output`, `mark_command_finished` |
| `alternate-screen-enter`, `alternate-screen-exit` | the terminal changes screens           |
| `tab-change`, `user:NAME`                         | you send them                          |

Send an event yourself, for example to turn an effect on and off with a key when
the group has `animation_toggle user:rain`:

```crystal
surface.shader_event("user:rain")
```

## Shaders that move content

A shader that shows the picture elsewhere, such as a curved screen, tells the
view where a pixel comes from, so clicks and selections land on what is seen:

```hlsl
public float2 pointer_map(float2 pos, KittyCustomShaderData d) {
    return float2(1.0 - pos.x, pos.y);
}
```

It runs at load and at each resize, so of `d` only `viewport_size_pixels` means
something. It counts for groups that cover the whole screen, without `attach`,
`output_texture` or an end to their animation, while they run. Put effects that
follow the mouse in front of the shader that moves the content.

## What it costs

- Without shaders, nothing changes: a window draws only what changed.
- With shaders, each frame draws the whole window, and floating panes are not
  handed to the compositor as layers of their own.
- An animation runs only the shaders again, not the panes, and rests while the
  window is hidden. A larger `animation_step` saves power.
- On a compositor without dma-bufs, every frame is copied through memory, which
  costs far more than the shaders.

## Limits

- `active_window_geometry` is the surface less its padding; `central_area` and
  the rectangles of the window are the whole surface.
- `mouse_pointer_hidden` is always 0.
- A group cannot read the texture it draws to; it gets the picture instead.
- In a group with a small viewport, the whole picture is scaled into it.
- An unknown directive or event is an error, as is a shader that does not
  compile. A shader that compiles but is refused by the graphics driver is
  logged, and the window is drawn without shaders.
