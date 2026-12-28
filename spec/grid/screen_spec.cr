require "spec"
require "../../src/tesserula"

private alias Grid = Tesserula::Grid

# What a screen that never flattened *surface* before holds.
private def fresh(surface : Grid::Surface) : Grid::Screen
  Grid::Screen.new.tap(&.compose(surface, surface.root, 8, 16))
end

describe Grid::Screen do
  it "flattens again only the rows written" do
    surface = Grid::Surface.new(10, 4)
    screen = fresh(surface)
    screen.changed.to_a.should eq [true] * 4
    screen.changed.fill(false)
    screen.compose(surface, surface.root, 8, 16)
    screen.changed.to_a.should eq [false] * 4
    surface.root.paint(&.text(0, 2, "x"))
    screen.compose(surface, surface.root, 8, 16)
    screen.changed.to_a.should eq [false, false, true, false]
  end

  it "holds what a new screen would after any changes" do
    random = Random.new(11)
    surface = Grid::Surface.new(24, 9)
    root = surface.root
    regions = [root, root.add("a", 2, 1, 10, 5), root.add("b", 8, 3, 12, 5)]
    regions << regions[1].add("c", 1, 1, 6, 3)
    styles = [Grid::Style.new, Grid::Style.new(fg: 1, bold: true), Grid::Style.new(bg: 4), Grid::Style.new(reverse: true)]
    words = ["hello", "你好", "e\u0301", "x", "🎉🎉"]
    square = Tesserula::Glyphs::Vector.parse("fill=nonzero,fg:M0 0H10V10H0z".to_slice, "0,0,10,10", nil, nil)
    screen = fresh(surface)
    before = screen.inks.dup
    2000.times do |step|
      region = regions.sample(random)
      style = styles.sample(random)
      case random.rand(19)
      when 0..3 then region.paint(&.text(random.rand(-1..12), random.rand(6), words.sample(random), style))
      when 4    then region.paint(&.fill(random.rand(8), random.rand(4), 5, 2, '你', style))
      when 5    then region.paint(&.clear(style))
      when 6    then region.visible = random.next_bool unless region == root
      when 7    then region.focus
      when 8    then region.cursor = random.next_bool ? Grid::Cursor.new(random.rand(12), random.rand(6)) : nil
      when 9    then region.background = style
      when 10   then surface.theme = Grid::Theme.new(background: random.next_bool ? "#101010" : "#202020") if random.rand(8) == 0
      when 11   then region.move(random.rand(-2..14), random.rand(-2..6)) unless region == root
      when 12   then region.content_size = random.next_bool ? {random.rand(1..30), random.rand(1..12)} : nil
      when 13   then region.scroll_to(random.rand(4), random.rand(16) / 4)
      when 14   then random.next_bool ? region.raise_to_top : region.lower_to_bottom unless region == root
      when 15   then region.resize(random.rand(1..14), random.rand(1..7)) unless region == root
      when 16   then region.paint(&.big(1, 1, 4, 2, "Hi", 2.0, style)) if random.rand(4) == 0
      when 17   then surface.compact_styles if random.rand(8) == 0
      when 18   then region.glyphs = random.rand(4) == 0 ? {'x'.ord.to_u32 => square} : nil
      end
      screen.changed.fill(false)
      screen.compose(surface, root, 8, 16)
      expected = fresh(surface)
      fail "step #{step}: not what a new screen holds" unless screen.inks == expected.inks
      screen.caret.should eq expected.caret
      screen.vectors.should eq expected.vectors
      screen.rows.times do |y|
        line = y * screen.cols
        next if screen.changed[y] || screen.inks[line, screen.cols] == before[line, screen.cols]
        fail "step #{step}: row #{y} changed without its flag"
      end
      before = screen.inks.dup
    end
  end
end
