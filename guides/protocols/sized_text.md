# Sized text

Kitty's text sizing draws text larger than a cell, or a smaller font inside its
cells. The call is a method of `Terminal`.

| Sequence | Form                                          | Call          |
|----------|-----------------------------------------------|---------------|
| OSC 66   | `OSC 66 ; s=2:w=0:n=1:d=2:v=0:h=0 ; TEXT ST`  | `write_sized` |

| Key      | Argument             | Meaning                                              |
|----------|----------------------|------------------------------------------------------|
| `s`      | `scale:`             | rows of the block and times the size, 1-7            |
| `w`      | `width:`             | width in cells at scale 1; 0 the text's own, else 1-7 |
| `n`, `d` | `fraction:`          | `{n, d}`, both 0-15, n below d: a smaller font inside |
| `v`, `h` | `valign:`, `halign:` | `Align::Start`, `End`, `Center` (0, 1, 2)            |

```crystal
term.write_sized("Title", scale: 2)
term.write_sized("½", width: 1, fraction: {1, 2}, valign: :center, halign: :center)
```

- The cursor moves past the block; at the right margin it wraps first.
- `tesserula/vt` drops text over 4096 bytes in one sequence.

Back to [Protocols](../protocols.md).
