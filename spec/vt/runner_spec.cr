require "spec"
require "base64"
require "digest/sha256"
require "../../src/tesserula/vt/runner"

private def rig
  surface = Tesserula::Grid::Surface.new(20, 5)
  view = Tesserula::Terminal::View.new(surface.root)
  runner = Tesserula::VT::Runner.new(view)
  surface.root.focus
  {surface, runner}
end

describe Tesserula::VT::Runner do
  it "sends a paste once" do
    surface, runner = rig
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e[?2004h")
    surface.pasted("abc")
    sent.should eq ["\e[200~abc\e[201~"]
  end

  it "pastes once on ctrl+shift+v" do
    surface, runner = rig
    asked = 0
    surface.paster = -> { asked += 1; nil }
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    mods = Tesserula::Mods::Control | Tesserula::Mods::Shift
    surface.key(Tesserula::KeyEvent.new(code: 'v'.ord.to_u32, mods: mods))
    surface.key(Tesserula::KeyEvent.new(code: 'v'.ord.to_u32, mods: mods, action: Tesserula::KeyAction::Release))
    asked.should eq 1
    sent.should eq [] of String
  end

  it "passes drops to a program that takes them" do
    surface, runner = rig
    accepted = [] of {String?, Tesserula::Grid::DragAction, Tesserula::Grid::DragAction}
    finished = [] of Tesserula::Grid::DragAction
    surface.drop_host = {
      ->(m : String?, a : Tesserula::Grid::DragAction, p : Tesserula::Grid::DragAction) { accepted << {m, a, p}; nil },
      ->(m : String, cb : Proc(Bytes?, Nil)) { cb.call("hi".to_slice); true },
      ->(a : Tesserula::Grid::DragAction) { finished << a; nil },
    }
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e]72;t=a\e\\")
    surface.drag_over(3, 1, 0.5, 0.5, ["text/plain"], Tesserula::Grid::DragAction::Copy)
    sent.join.should start_with "\e]72;t=m:x=3:y=1:"
    runner.emulator.feed("\e]72;t=m:o=1;text/plain\e\\")
    accepted.last.should eq({"text/plain", Tesserula::Grid::DragAction::Copy, Tesserula::Grid::DragAction::Copy})
    sent.clear
    surface.drop_offered(3, 1, 0.5, 0.5, ["text/plain"]).should be_true
    sent.join.should start_with "\e]72;t=M:x=3:y=1:"
    sent.clear
    runner.emulator.feed("\e]72;t=r:x=1\e\\")
    sent.join.should contain Base64.strict_encode("hi")
    runner.emulator.feed("\e]72;t=r:o=1\e\\")
    finished.size.should eq 1
  end

  it "leaves drops to the view when the program takes none" do
    surface, _ = rig
    surface.drop_offered(1, 1, 0.5, 0.5, ["text/plain"]).should be_false
  end

  it "offers the program's drag after a press and a move" do
    surface, runner = rig
    offered = [] of Array(String)
    hand = nil
    surface.drag_offerer = ->(m : Array(String), a : Tesserula::Grid::DragAction, cb : Proc(Tesserula::Grid::DragUpdate, Nil)) {
      offered << m
      hand = cb
      true
    }
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e]72;t=o:x=1\e\\")
    surface.press(1, 1, 0.5, 0.5, 1, Tesserula::Mods::None)
    surface.motion(4, 1, 0.5, 0.5, Tesserula::Mods::None)
    sent.join.should start_with "\e]72;t=o:x=4:y=1:"
    sent.clear
    runner.emulator.feed("\e]72;t=o:o=1;text/plain\e\\")
    runner.emulator.feed("\e]72;t=P:x=-1\e\\")
    offered.should eq [["text/plain"]]
    sent.join.should contain "t=E;OK"
  end

  it "passes the scrolling device and gesture on to detailed reports" do
    surface, runner = rig
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e[?1000h\e[?5523h")
    detail = Tesserula::Grid::ScrollDetail.new(Tesserula::Grid::ScrollSource::Finger,
      Tesserula::Grid::ScrollPhase::Began, momentum: true)
    surface.scroll(1, 1, 0.5, 0.5, 0.0, 0.0, Tesserula::Mods::None, true, false, detail)
    sent.last.should match /;0;0;2;2;1;1M\z/
  end

  it "hands signed resume reports to its records" do
    _, runner = rig
    records = Tesserula::Resume::Records.new
    runner.resume = records
    runner.emulator.resume_token = "t"
    body = "pid=#{Process.pid}:time=#{Time.utc.to_unix}:argv=#{Base64.strict_encode("/bin/sh")}"
    runner.emulator.feed("\e]7577;#{body}:mac=#{Digest::SHA256.hexdigest("#{body}:t")}\e\\")
    records.to_a.map(&.argv).should eq [["/bin/sh"]]
    body = "pid=#{Process.pid}:time=#{Time.utc.to_unix}:clear=1"
    runner.emulator.feed("\e]7577;#{body}:mac=#{Digest::SHA256.hexdigest("#{body}:t")}\e\\")
    records.to_a.should be_empty
  end

  it "names the terminal to its program and hands it to another image" do
    surface = Tesserula::Grid::Surface.new(20, 5)
    view = Tesserula::Terminal::View.new(surface.root)
    options = Tesserula::VT::Emulator::Options.new(name: "asekii", version: "9.9")
    runner = Tesserula::VT::Runner.new(view, options)
    runner.resume = Tesserula::Resume::Records.new
    runner.start(["sh", "-c", "echo $TERM_PROGRAM $TERM_PROGRAM_VERSION ${OSC7577_TOKEN:+token} ${TERM_FEATURES:+features}; read a; echo $a"], env: {"TERM_PROGRAM_VERSION" => "given"})
    pty = runner.program.pty
    read = ->(want : String) do
      got = IO::Memory.new
      buf = Bytes.new(256)
      deadline = Tesserula.now_ms + 5000
      until got.to_s.includes?(want)
        fail "still waiting for #{want.inspect}: #{got}" if Tesserula.now_ms > deadline
        pty.readable? ? got.write(buf[0, pty.read(buf)]) : sleep(2.milliseconds)
      end
      got.to_s
    end
    read.call("features").should contain "asekii given token features"
    token = runner.emulator.resume_token
    fd, pid = runner.hand_off.not_nil!

    view2 = Tesserula::Terminal::View.new(Tesserula::Grid::Surface.new(20, 5).root)
    runner2 = Tesserula::VT::Runner.new(view2)
    records = runner2.resume = Tesserula::Resume::Records.new
    runner2.adopt(fd, pid, token: token)
    runner2.emulator.resume_token.should eq token
    records.leader.should eq pid
    runner2.program.write("over\r")
    pty = runner2.program.pty
    read.call("over\r\n").should contain "over"
    runner2.close
  end

  it "mirrors a program that runs elsewhere" do
    surface, runner = rig
    input = [] of String
    sizes = [] of {Int32, Int32}
    runner.connect(->(bytes : Bytes) { input << String.new(bytes); nil }, ->(c : Int32, r : Int32) { sizes << {c, r}; nil })
    runner.connected?.should be_true
    sizes.should eq [{20, 5}]
    expect_raises(IO::Error) { runner.start }
    runner.receive("hi\e[c\e[?2004h")
    runner.view.terminal.row_text(0).should eq "hi"
    input.should be_empty
    surface.pasted("p")
    input.should eq ["\e[200~p\e[201~"]
    surface.resize(30, 6)
    sizes.last.should eq({30, 6})
    runner.view.terminal.size.should eq({20, 5})
    runner.mirror_size(25, 4)
    runner.view.terminal.size.should eq({25, 4})
    runner.close
    surface.pasted("q")
    input.size.should eq 1
  end

  it "reports the focus of the region while the window has it, and the window's" do
    surface, runner = rig
    other = surface.root.add("other", 0, 0, 1, 1, focusable: true)
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e[?1004h")
    other.focus
    surface.root.focus
    sent.should eq ["\e[O", "\e[I"]
    surface.active = false
    surface.active = true
    sent.should eq ["\e[O", "\e[I", "\e[O", "\e[I"]
    runner.connect(->(bytes : Bytes) { sent << String.new(bytes); nil }, ->(c : Int32, r : Int32) { })
    sent.clear
    other.focus
    surface.root.focus
    sent.should be_empty
    surface.active = false
    sent.should eq ["\e[O"]
  end

  it "moves the cursor on the prompt where it is clicked" do
    surface, runner = rig
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.feed("above\r\n\e]133;A;click_events=1\a$ abcdef")
    surface.press(3, 0, 0.5, 0.5, 1, Tesserula::Mods::None)
    surface.release(3, 0, 0.5, 0.5, 1, Tesserula::Mods::None)
    sent.should be_empty
    surface.press(6, 1, 0.5, 0.5, 1, Tesserula::Mods::None)
    surface.release(6, 1, 0.5, 0.5, 1, Tesserula::Mods::None)
    sent.should eq ["\e[<0;7;2M"]
  end

  it "brings the window's state up to date before what it is fed" do
    surface, runner = rig
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    surface.suspended = true
    runner.feed("\e[11t")
    sent.should eq ["\e[2t"]
  end

  it "keeps the mirrored prompt when it takes the mirrored size" do
    surface = Tesserula::Grid::Surface.new(20, 6)
    runner = Tesserula::VT::Runner.new(Tesserula::Terminal::View.new(surface.root))
    runner.connect(->(bytes : Bytes) { }, ->(cols : Int32, rows : Int32) { })
    runner.receive("above\r\n\e]133;A\a$ abc")
    runner.mirror_size(30, 8)
    term = runner.view.terminal
    term.row_text(1).should eq "$ abc"
    term.redraws_prompt?.should be_true
  end

  it "reports whether the window is iconified and the screen's size" do
    surface = Tesserula::Grid::Surface.new(20, 6)
    runner = Tesserula::VT::Runner.new(Tesserula::Terminal::View.new(surface.root))
    runner.connect(->(bytes : Bytes) { }, ->(cols : Int32, rows : Int32) { })
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    surface.suspended = true
    surface.screen_pixels = {1920, 1080}
    runner.receive("\e[11t\e[15t")
    runner.emulator.iconified?.should be_true
    runner.emulator.screen_pixels.should eq({1920, 1080})
  end

  it "asks the user before a program sends files" do
    surface = Tesserula::Grid::Surface.new(20, 6)
    options = Tesserula::VT::Emulator::Options.new(file_transfer: true)
    runner = Tesserula::VT::Runner.new(Tesserula::Terminal::View.new(surface.root), options)
    asked = [] of String
    surface.confirmer = ->(question : String, answer : Proc(Bool, Nil)) { asked << question; answer.call(true); true }
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e]5113;ac=send;id=t1\e\\")
    asked.should eq ["A program wants to write files to this computer. Allow it?"]
    sent.join.should contain "id=t1;st=T0s"
  end

  it "follows its view to another region" do
    surface = Tesserula::Grid::Surface.new(20, 6)
    a = surface.root.add("a") { |w, h| {0, 0, w, h // 2} }
    b = surface.root.add("b") { |w, h| {0, h // 2, w, h - h // 2} }
    view = Tesserula::Terminal::View.new(a)
    runner = Tesserula::VT::Runner.new(view)
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    expect_raises(ArgumentError) { view.region = Tesserula::Grid::Surface.new(5, 5).root }
    moves = [] of String
    view.on_region { |region| moves << region.name }
    view.region = b
    moves.should eq ["b"]
    a.own_action?("terminal.copy").should be_nil
    b.own_action?("terminal.copy").should_not be_nil
    surface.focus(a)
    surface.pasted("old")
    surface.focus(b)
    surface.pasted("new")
    sent.should eq ["new"]
    view.terminal.size.should eq({20, 3})
  end

  it "lets go of its view on close" do
    surface, runner = rig
    sent = [] of String
    runner.emulator.on_output { |bytes| sent << String.new(bytes) }
    runner.emulator.feed("\e[?2004h")
    runner.close
    runner.closed?.should be_true
    runner.program.running?.should be_false
    surface.pasted("abc")
    surface.theme = surface.theme
    sent.should be_empty

    again = Tesserula::VT::Runner.new(runner.view)
    again.emulator.on_output { |bytes| sent << String.new(bytes) }
    surface.pasted("abc")
    sent.should eq ["abc"]
  end

  describe "with tmux control mode" do
    it "shows the panes, sends keys to the focused one and ends" do
      surface, runner = rig
      sent = [] of String
      runner.emulator.on_output { |bytes| sent << String.new(bytes) }
      e = runner.emulator
      e.feed("\eP1000p%begin 1 1 0\n%end 1 1 0\n%begin 2 2 1\n%end 2 2 1\n")
      body = "20x5,0,0{10x5,0,0,1,9x5,11,0,2}"
      sum = Tesserula::VT::Tmux::Layout.checksum(body).to_s(16).rjust(4, '0')
      e.feed("%begin 3 3 1\n@1 1 0 #{sum},#{body} sh\n%end 3 3 1\n")
      e.feed("%begin 9 9 1\n%end 9 9 1\n" * 8)
      e.feed("%output %2 right\n%output %1 left\n")
      panes = runner.tmux_panes.not_nil!
      panes.shown.sort.should eq [1, 2]
      right = panes.view?(2).not_nil!
      {right.region.screen_x, right.region.width}.should eq({11, 9})
      right.terminal.row_text(0).should eq "right"
      panes.view?(1).not_nil!.region.focused?.should be_true
      sent.clear
      surface.press(12, 1, 0.5, 0.5, 1, Tesserula::Mods::None)
      right.region.focused?.should be_true
      sent.join.should contain "select-pane -t %2"
      sent.clear
      surface.text("x")
      sent.join.should eq "send-keys -H -t %2 78\n"
      e.feed("%output %1 more\n")
      right.region.focused?.should be_true
      e.feed("%exit\n\e\\")
      runner.tmux_panes.should be_nil
      surface.root.focused?.should be_true
    end

    it "keeps keys the panes refuse off tmux's control channel" do
      surface, runner = rig
      sent = [] of String
      runner.emulator.on_output { |bytes| sent << String.new(bytes) }
      e = runner.emulator
      e.feed("\e[>10u")
      e.feed("\eP1000p%begin 1 1 0\n%end 1 1 0\n%begin 2 2 1\n%end 2 2 1\n")
      body = "20x5,0,0,1"
      sum = Tesserula::VT::Tmux::Layout.checksum(body).to_s(16).rjust(4, '0')
      e.feed("%begin 3 3 1\n@1 1 0 #{sum},#{body} sh\n%end 3 3 1\n")
      e.feed("%begin 9 9 1\n%end 9 9 1\n" * 8)
      runner.tmux_panes.not_nil!.view?(1).not_nil!.region.focused?.should be_true
      sent.clear
      surface.key(Tesserula::KeyEvent.new(code: 'v'.ord.to_u32, action: Tesserula::KeyAction::Release))
      sent.should be_empty
    end

    it "shows tmux again after it ended" do
      surface, runner = rig
      e = runner.emulator
      body = "20x5,0,0,1"
      sum = Tesserula::VT::Tmux::Layout.checksum(body).to_s(16).rjust(4, '0')
      2.times do
        e.feed("\eP1000p%begin 1 1 0\n%end 1 1 0\n%begin 2 2 1\n%end 2 2 1\n")
        e.feed("%begin 3 3 1\n@1 1 0 #{sum},#{body} sh\n%end 3 3 1\n")
        e.feed("%begin 9 9 1\n%end 9 9 1\n" * 8)
        runner.tmux_panes.not_nil!.shown.should eq [1]
        e.feed("%exit\n\e\\")
        runner.tmux_panes.should be_nil
      end
    end
  end
end
