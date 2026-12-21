require "base64"
require "./spec_helper"

# Feeds *t*'s capture to a fresh terminal of the same size and checks that it
# holds the same cells, history, cursor and capture.
private def round_trip(t : Rig) : Rig
  vt = t.capture
  copy = term(t.cols, t.rows)
  copy.feed(vt)
  copy.history_size.should eq t.history_size
  t.rows.times do |y|
    t.cols.times { |x| copy.cell(x, y).should eq t.cell(x, y) }
  end
  copy.cursor.should eq t.cursor
  copy.cursor_visible?.should eq t.cursor_visible?
  copy.cursor_style.should eq t.cursor_style
  copy.text.should eq t.text
  copy.html.should eq t.html
  copy.capture.should eq vt
  copy
end

# What shows each image placed on *t*'s screen.
private def placed(t : Rig) : Array(String)
  t.terminal.graphics.placements.map do |p|
    {p.cell, p.cols, p.rows, p.source, p.offset, p.z, p.contain?, p.layer, p.image.width,
     p.parent.try(&.cell), t.terminal.image_store.name_of?(p)}.inspect
  end
end

private def image(width = 2, height = 2, value = 200_u8) : Tesserula::Terminal::Image
  Tesserula::Terminal::Image.new(width, height, Bytes.new(width * height * 4, value))
end

describe "captures" do
  it "round trips styles, colors and hyperlinks" do
    t = term(20, 4)
    t.feed("\e[1;3;4:3;58;5;9;38;5;196;48;2;10;20;30mstyled\e[0m plain\r\n")
    t.feed("\e[7;9;53mrev\e[0m \e]8;id=a;http://x\e\\link\e]8;;\e\\\r\n")
    t.feed("\e[44m\e[K\e[0mbg row")
    round_trip(t)
  end

  it "round trips wide characters, clusters and wraps" do
    t = term(5, 3)
    t.feed("abcd世界e\r\nab\u{1F468}‍\u{1F469}x\r\naé")
    t.feed("abcdefghijk")
    round_trip(t)
  end

  it "round trips history" do
    t = term(6, 3)
    20.times { |i| t.feed("\e[3#{i % 8}mline#{i}\r\n") }
    t.feed("\e[0mlast")
    round_trip(t)
    t.capture(history: false).should_not contain "line0"
  end

  it "round trips the cursor, its pending wrap, pen, visibility and shape" do
    t = term(5, 2)
    t.feed("abcde\e[5 q\e[?25l\e[32;41m")
    copy = round_trip(t)
    t.feed("x")
    copy.feed("x")
    copy.capture.should eq t.capture
  end

  it "round trips shell integration marks, line sizes and sized text" do
    t = term(10, 4)
    t.feed("\e]133;A\e\\$ ls\r\n\e]133;C\e\\out\r\n\e]133;D;2\e\\\e#6wide\r\n\e#3big\r\n")
    t.feed("\e]66;s=2;hi\a")
    round_trip(t)
    t.capture.should contain "\e]133;A\e\\"
  end

  it "round trips a wide character wrapping from the last column" do
    t = term(5, 2)
    t.feed("abcd世x")
    round_trip(t)
  end

  it "writes to an IO" do
    t = term(5, 1)
    t.feed("hi")
    io = IO::Memory.new
    t.capture(io)
    io.to_s.should eq t.capture
  end

  describe "with state" do
    it "recreates both screens, modes, keyboard flags and margins" do
      t = term(10, 5)
      t.feed("main\r\nscreen\e[?2004h\e[?1000h\e[>1u\e[?1049h\e[>3u\e[2;4r\e[?6h\e[2;3Halt")
      copy = term(10, 5)
      copy.feed(t.capture(state: true))
      copy.mode?(Tesserula::Terminal::Mode::AltScreen).should be_true
      copy.mode?(VT::Emulator::Mode::BracketedPaste).should be_true
      copy.mode?(Tesserula::Terminal::Mode::Origin).should be_true
      copy.mouse_tracking?.should be_true
      copy.cursor.should eq t.cursor
      copy.margins.should eq t.margins
      copy.text.should eq t.text
      reply(copy, "\e[?u").should eq "\e[?3u"
      copy.feed("\e[?1049l")
      t.feed("\e[?1049l")
      copy.text.should eq t.text
      copy.cursor.should eq t.cursor
      reply(copy, "\e[?u").should eq "\e[?1u"
    end

    it "carries the titles" do
      t = term(10, 2)
      t.feed("\e]2;build: ok\a\e]1;icon\a")
      copy = term(10, 2)
      copy.feed(t.capture(state: true))
      copy.title.should eq "build: ok"
      copy.icon_title.should eq "icon"
    end

    it "matches the capture without state when nothing changed" do
      t = term(6, 2)
      t.feed("hi")
      t.capture(state: true).should eq t.capture
    end
  end

  describe "with images" do
    it "recreates images by id, their placements and those placed by the host" do
      t = term(10, 4)
      t.terminal.image_store.store(7, image, 3)
      frame = t.terminal.image_store.place(7, 1, at: {2, 1}, cols: 2, rows: 1, z: 5, offset: {1, 2})
      t.terminal.image_store.store(8, image(3, 1))
      t.terminal.image_store.place(8, 2, relative_to: frame, at: {-1, 1}, cursor: Tesserula::Terminal::ImageCursor::Stay)
      t.terminal.place_image(image(4, 4), at: {5, 2}, cols: 3, rows: 2, contain: true, layer: :below_text)
      t.feed("\e_Ga=p,U=1,q=2,i=8,p=4,c=2,r=1\e\\")
      capture = t.capture(images: true)
      copy = term(10, 4)
      copy.feed(capture)
      String.new(copy.take_output).should eq ""
      placed(copy).sort.should eq placed(t).sort
      copy.terminal.image_store.id_for_number?(3).should eq 7
      copy.terminal.image_store.virtual?(8, 4).should_not be_nil
      copy.capture(images: true).should eq capture
    end

    it "recreates the frames and animation of an image" do
      t = term(10, 4)
      t.feed("\e_Ga=t,q=2,i=5,f=32,s=1,v=1;#{Base64.strict_encode(Bytes[1, 2, 3, 255])}\e\\")
      t.feed("\e_Ga=f,q=2,i=5,z=90,f=32,s=1,v=1;#{Base64.strict_encode(Bytes[4, 5, 6, 255])}\e\\")
      t.feed("\e_Ga=a,q=2,i=5,s=3,v=4,c=2\e\\")
      copy = term(10, 4)
      copy.feed(t.capture(images: true))
      a = t.terminal.image_store[5]?.not_nil!
      b = copy.terminal.image_store[5]?.not_nil!
      {b.frame_count, b.frame(1), b.gap(1), b.current, b.playback, b.loops}.should eq(
        {a.frame_count, a.frame(1), a.gap(1), a.current, a.playback, a.loops})
    end

    it "recreates the cells that show images placed virtually" do
      t = term(10, 4)
      t.terminal.image_store.store(9, image(16, 16))
      t.feed("\e_Ga=p,U=1,q=2,i=9,c=2,r=1\e\\\e[38;5;9m\u{10EEEE}\u{305}\u{305}\u{10EEEE}\u{305}\u{30D}\e[0m\r\nx")
      copy = term(10, 4)
      copy.feed(t.capture(images: true))
      String.new(copy.take_output).should eq ""
      copy.terminal.graphics.inline.size.should eq t.terminal.graphics.inline.size
      copy.terminal.graphics.inline.size.should eq 1
      2.times { |x| copy.cell(x, 0).should eq t.cell(x, 0) }
      copy.capture(images: true).should eq t.capture(images: true)
    end

    it "leaves images out without images" do
      t = term(10, 4)
      t.terminal.place_image(image, at: {1, 1})
      t.capture.should_not contain "\e_G"
    end
  end
end
