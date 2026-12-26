require "./shapes"

module Tesserula::Render
  # Block Elements, U+2580–U+259F, and the corner triangles of Geometric
  # Shapes, U+25E2–U+25E5, U+25F8–U+25FA and U+25FF.
  class SpriteCanvas
    sprite(0x2580) { block(1, 0.5) }
    sprite(0x2581..0x2587) { |i| block(1, (i + 1) / 8, y: 2) }
    sprite(0x2588) { block(1, 1) }
    sprite(0x2589..0x258F) { |i| block((7 - i) / 8, 1) }
    sprite(0x2590) { block(0.5, 1, x: 2) }
    sprites(0x2591, {0x40_u8, MEDIUM, 0xc0_u8}) { |value| block(1, 1, value: value) }
    sprite(0x2594) { block(1, 0.125) }
    sprite(0x2595) { block(0.125, 1, x: 2) }
    sprites(0x2596, {4, 8, 1, 13, 9, 7, 11, 2, 6, 14}) { |bits| grid(2, bits) }

    sprites(0x25E2, %w(682 068 062 082)) { |points| fill_path(polygon(points)) }
    sprites(0x25F8, %w(062 082 068)) { |points| inner_stroke(polygon(points), light) }
    sprite(0x25FF) { inner_stroke(polygon("682"), light) }
  end
end
