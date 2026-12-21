require "./spec_helper"

private def key(t, k : Tesserula::Key? = nil, code = 0, mods = Tesserula::Mods::None, text = "") : String
  t.take_output
  t.key(Tesserula::KeyEvent.new(k, code.to_u32, mods, text: text))
  String.new(t.take_output)
end

describe VT::Emulator do
  it "sends cursor keys in normal, application and VT52 mode" do
    t = term
    key(t, Tesserula::Key::Up).should eq "\e[A"
    t.feed("\e[?1h")
    key(t, Tesserula::Key::Up).should eq "\eOA"
    key(t, Tesserula::Key::Left, mods: Tesserula::Mods::Control).should eq "\e[1;5D"
    t.feed("\e[?2l")
    key(t, Tesserula::Key::Up).should eq "\eA"
  end

  it "sends function and editing keys" do
    t = term
    key(t, Tesserula::Key::F1).should eq "\eOP"
    key(t, Tesserula::Key::F5).should eq "\e[15~"
    key(t, Tesserula::Key::F12, mods: Tesserula::Mods::Shift).should eq "\e[24;2~"
    key(t, Tesserula::Key::Delete).should eq "\e[3~"
    key(t, Tesserula::Key::PageDown).should eq "\e[6~"
  end

  it "sends the keypad in numeric and application mode" do
    t = term
    key(t, Tesserula::Key::KP5).should eq "5"
    t.feed("\e=")
    key(t, Tesserula::Key::KP5).should eq "\eOu"
    key(t, Tesserula::Key::KPEnter).should eq "\eOM"
  end

  it "sends Return, Backspace, Tab and Escape" do
    t = term
    key(t, Tesserula::Key::Return).should eq "\r"
    t.feed("\e[20h")
    key(t, Tesserula::Key::Return).should eq "\r\n"
    key(t, Tesserula::Key::Backspace).should eq "\x7f"
    t.feed("\e[?67h")
    key(t, Tesserula::Key::Backspace).should eq "\b"
    key(t, Tesserula::Key::Tab, mods: Tesserula::Mods::Shift).should eq "\e[Z"
    key(t, Tesserula::Key::Escape, mods: Tesserula::Mods::Alt).should eq "\e\e"
  end

  it "sends control characters and Alt as ESC" do
    t = term
    key(t, code: 'c'.ord, mods: Tesserula::Mods::Control, text: "c").should eq "\x03"
    key(t, code: 'x'.ord, mods: Tesserula::Mods::Alt, text: "x").should eq "\ex"
    key(t, code: 'é'.ord, text: "é").should eq "é"
  end

  it "sends user-defined keys on shifted F6-F20" do
    t = term
    t.feed("\eP1;1|17/6869\e\\")
    key(t, Tesserula::Key::F6, mods: Tesserula::Mods::Shift).should eq "hi"
    key(t, Tesserula::Key::F6).should eq "\e[17~"
  end

  it "drops input while the keyboard is locked" do
    t = term
    t.feed("\e[2h")
    key(t, code: 'a'.ord, text: "a").should eq ""
  end

  it "echoes locally with send/receive mode reset" do
    t = term
    t.feed("\e[12l")
    t.text("hi")
    t.row_text(0).should eq "hi"
  end

  it "brackets pastes" do
    t = term
    t.paste("a\nb")
    String.new(t.take_output).should eq "a\rb"
    t.feed("\e[?2004h")
    t.paste("x")
    String.new(t.take_output).should eq "\e[200~x\e[201~"
  end

  it "reports focus" do
    t = term
    t.focused = true
    t.output?.should be_false
    t.feed("\e[?1004h")
    t.focused = false
    String.new(t.take_output).should eq "\e[O"
  end

  it "reports the mouse in the modes asked for" do
    t = term
    t.mouse(VT::Emulator::MouseAction::Press, 1, 2, 3).should be_false
    t.feed("\e[?1000h\e[?1006h")
    t.mouse(VT::Emulator::MouseAction::Press, 1, 2, 3, Tesserula::Mods::Control)
    t.mouse(VT::Emulator::MouseAction::Release, 1, 2, 3)
    t.mouse(VT::Emulator::MouseAction::Motion, 0, 2, 3).should be_false
    String.new(t.take_output).should eq "\e[<16;3;4M\e[<0;3;4m"
    t.feed("\e[?1006l\e[?1002h")
    t.mouse(VT::Emulator::MouseAction::Motion, 1, 0, 0, held: true)
    t.mouse_scroll(0, 0, 0.0, -1.0)
    String.new(t.take_output).should eq "\e[M@!!\e[M`!!"
  end

  it "sends the wheel as cursor keys on the alternate screen (1007)" do
    t = term
    t.mouse_scroll(0, 0, 0.0, 2.0).should be_false
    t.feed("\e[?1049h\e[?1h")
    t.mouse_scroll(0, 0, 0.0, 2.0).should be_true
    t.mouse_scroll(0, 0, 0.0, -0.5).should be_true
    t.mouse_scroll(0, 0, 0.0, -0.5).should be_true
    String.new(t.take_output).should eq "\eOB\eOB\eOA"
    t.feed("\e[?1007l")
    t.mouse_scroll(0, 0, 0.0, 1.0).should be_false
  end

  it "reports motion only when the pointer reaches another cell" do
    t = term
    t.feed("\e[?1002h\e[?1006h")
    t.mouse(VT::Emulator::MouseAction::Press, 1, 2, 3)
    t.mouse(VT::Emulator::MouseAction::Motion, 1, 2, 3, held: true).should be_false
    t.mouse(VT::Emulator::MouseAction::Motion, 1, 3, 3, held: true).should be_true
    t.mouse(VT::Emulator::MouseAction::Motion, 1, 3, 3, held: true).should be_false
    t.mouse(VT::Emulator::MouseAction::Release, 1, 3, 3)
    String.new(t.take_output).should eq "\e[<0;3;4M\e[<32;4;4M\e[<0;4;4m"
    t.feed("\e[?1016h")
    t.mouse(VT::Emulator::MouseAction::Press, 1, 3, 3, pixel: {30, 60})
    t.mouse(VT::Emulator::MouseAction::Motion, 1, 3, 3, held: true, pixel: {31, 60}).should be_true
  end
end
