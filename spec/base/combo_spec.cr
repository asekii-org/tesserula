require "spec"
require "../../src/tesserula/base"

describe Tesserula::Gestures::Combo do
  it "writes a combo as a binding that parses back to it" do
    Tesserula::Key.values.each do |key|
      combo = Tesserula::Gestures::Combo.new(Tesserula::Mods::Control | Tesserula::Mods::Shift, Tesserula::Gestures::KeyId.new(key))
      combo.binding.should eq combo.binding.downcase
      Tesserula::Gestures::Combo.parse(combo.binding).should eq combo
    end
    {"ctrl+e", "shift+tab", "delete", "page_up", "ctrl+plus", "alt+space", "f5", "super+kp_enter"}.each do |s|
      Tesserula::Gestures::Combo.parse(s).binding.should eq s
    end
  end

  it "keeps capitalized key names in to_s" do
    Tesserula::Gestures::Combo.parse("delete").to_s.should eq "Delete"
    Tesserula::Gestures::Combo.parse("ctrl+page_up").to_s.should eq "ctrl+PageUp"
    Tesserula::Gestures::Combo.parse("ctrl+e").to_s.should eq "ctrl+e"
  end

  it "reads modifier aliases and keys by their place on the keyboard" do
    Tesserula::Gestures::Combo.parse("cmd+d").binding.should eq "super+d"
    Tesserula::Gestures::Combo.parse("opt+meta+x").binding.should eq "alt+super+x"
    Tesserula::Gestures::Combo.parse("ctrl+[KeyA]").binding.should eq "ctrl+[KeyA]"
    Tesserula::Gestures::Combo.parse("[Slash]").key.code.should eq '/'.ord
    Tesserula::Gestures::Combo.parse("[ArrowLeft]").binding.should eq "left"
    expect_raises(ArgumentError, /unknown physical key/) { Tesserula::Gestures::Combo.parse("[Nope]") }
    # On an AZERTY layout the key in the place of A types q, whose base key is a.
    ev = Tesserula::KeyEvent.new(code: 'q'.ord.to_u32, base: 'a'.ord.to_u32, mods: Tesserula::Mods::Control)
    combos = [] of String
    Tesserula::Gestures::Combo.each_of(ev) { |c| combos << c.binding }
    combos.should eq ["ctrl+q", "ctrl+a", "ctrl+[KeyA]"]
    # With shift the key of 1 types !; its base key still names the place.
    ev = Tesserula::KeyEvent.new(code: '!'.ord.to_u32, shifted: '!'.ord.to_u32, base: '1'.ord.to_u32,
      mods: Tesserula::Mods::Control | Tesserula::Mods::Shift)
    combos.clear
    Tesserula::Gestures::Combo.each_of(ev) { |c| combos << c.binding }
    combos.should eq ["ctrl+shift+!", "ctrl+!", "ctrl+shift+1", "ctrl+shift+[Digit1]"]
    # On a Belgian layout 0 takes shift; ctrl+0 still names the key.
    ev = Tesserula::KeyEvent.new(code: '0'.ord.to_u32, shifted: '0'.ord.to_u32, base: '0'.ord.to_u32,
      mods: Tesserula::Mods::Control | Tesserula::Mods::Shift)
    combos.clear
    Tesserula::Gestures::Combo.each_of(ev) { |c| combos << c.binding }
    combos.should eq ["ctrl+shift+0", "ctrl+0", "ctrl+shift+[Digit0]"]
    # Shift on a letter capitalizes it; ctrl+shift+c stays apart from ctrl+c.
    ev = Tesserula::KeyEvent.new(code: 'c'.ord.to_u32, shifted: 'C'.ord.to_u32, base: 'c'.ord.to_u32,
      mods: Tesserula::Mods::Control | Tesserula::Mods::Shift)
    combos.clear
    Tesserula::Gestures::Combo.each_of(ev) { |c| combos << c.binding }
    combos.should_not contain "ctrl+c"
  end

  it "reads enter as return" do
    Tesserula::Gestures::Combo.parse("enter").should eq Tesserula::Gestures::Combo.parse("return")
    Tesserula::Gestures::Combo.parse("ctrl+Enter").binding.should eq "ctrl+return"
    Tesserula::Gestures::Combo.parse("[Enter]").key.key.should eq Tesserula::Key::Return
  end

  it "splits key sequences at blanks and at > after a key" do
    Tesserula::Gestures.steps("ctrl+b>c").map(&.binding).should eq ["ctrl+b", "c"]
    Tesserula::Gestures.steps("g g").map(&.binding).should eq ["g", "g"]
    Tesserula::Gestures.steps("alt+> >").map(&.binding).should eq ["alt+>", ">"]
    Tesserula::Gestures.steps("a>>").map(&.binding).should eq ["a", ">"]
    Tesserula::Gestures.canonical("shift+ctrl+b>[Digit1]").should eq "ctrl+shift+b [Digit1]"
  end
end
