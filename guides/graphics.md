# Images, glyphs and smooth scrolling

## Images

```crystal
pixels = Bytes.new(32 * 32 * 4, 255_u8) # straight RGBA, rows from the top
image = Tesserula::Terminal::Image.new(32, 32, pixels)
placed = term.place_image(image, cols: 8)
placed.move(20, 2)
placed.remove
```

`Image.read("plot.png")` and `Image.decode(bytes)` read PNG; set `Image.decoder`
for other formats.

- A size left out follows from the other one, or from the pixels.
- `at: {x, y}` places it there and leaves the cursor alone; else it goes to the
  cursor, which then moves on (`cursor: :after`, `:below` or `:stay`).
- `layer:` is `:above_text` (the default), `:below_text` or `:below_background`,
  `z:` orders images within it.
- Images scroll with the text. Erasing the whole screen removes them.

An image can hang on another one, and moves and goes with it:

```crystal
frame = term.place_image(image, cols: 22, rows: 12, at: {0, 0})
term.place_image(image, cols: 20, rows: 10, relative_to: frame, at: {1, 1}, z: 1)
```

### Changing and playing

```crystal
image.draw(Bytes.new(8 * 8 * 4, 128_u8), 4, 4, 8, 8) # over the frame shown

image.set_gap(0, 100)                # milliseconds
image.add_frame(pixels, 100)
image.play
image.stop
```

Every place that shows the image follows.

### Images in cells

An inline image is made of cells, which move, scroll and erase like text:

```crystal
icon = term.inline_image(image, cols: 2, rows: 1)
term.write_image(icon)
term.write(" a file")
```

## Glyphs

Draw characters of your own from SVG paths, for `GLYPH_CHARS` (U+100000 to
U+1003FF):

```crystal
heart = Tesserula::Terminal::Glyph.new(view_box: {0.0, 0.0, 24.0, 24.0}, width: 2) do |g|
  g.fill "M12 21C5 15 2 12 2 8a5 5 0 0 1 10-2 5 5 0 0 1 10 2c0 4-3 7-10 13Z", "#ff5566"
end
term.register_glyph('\u{100000}', heart)
term.write("\u{100000} ") # two cells wide: leave room
```

A paint of nil is the text's color. `stroke`, `clip` and
`Glyph::Gradient.linear` and `.radial` do the rest.

## Smooth scrolling

A smooth region scrolls by pixels. `scroll_by` returns how many new lines came
in, for you to write:

```crystal
region = term.smooth_region(0, 2, height: 10)
if region.scroll_by(5) > 0
  term.move_to(0, 11)
  term.write("the line coming in")
end
region.remove
```

The history needs none of this: a view scrolls it by pixels itself.
