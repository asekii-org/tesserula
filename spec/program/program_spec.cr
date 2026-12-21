require "spec"
require "../../src/tesserula/program"

private alias Program = Tesserula::Program
private alias Grid = Tesserula::Grid

# A host that waits for what the surface watches, as a window does.
private class Host
  getter surface = Grid::Surface.new(30, 5)
  getter view : Tesserula::Terminal::View
  getter program : Program
  getter output = IO::Memory.new
  getter exits = [] of Process::Status?
  @watched = {} of Int32 => Grid::Ready

  def initialize
    @view = Tesserula::Terminal::View.new(@surface.root)
    @program = Program.new(@view)
    @surface.watcher = ->(fd : Int32, ready : Grid::Ready?) do
      ready ? (@watched[fd] = ready) : @watched.delete(fd)
      nil
    end
    @program.on_output { |bytes| @output.write(bytes) }
    @program.on_exit { |status| @exits << status }
  end

  def run_until(& : -> Bool) : Nil
    deadline = Tesserula.now_ms + 5000
    until yield
      fail "still waiting after 5 s: #{@output}" if Tesserula.now_ms > deadline
      @watched.to_a.each { |(fd, ready)| @surface.ready(fd, ready) if ready.write? || @program.pty.readable? || hung_up? }
      @surface.run_timers
      @surface.begin_frame
      @surface.end_frame
      sleep 2.milliseconds
    end
  end

  private def hung_up? : Bool
    return false unless pid = @program.pty.pid
    Tesserula::Resume.stat(pid).nil? || File.read("/proc/#{pid}/stat").includes?(") Z ")
  end
end

describe Program do
  it "hands on output and tells the exit" do
    host = Host.new
    host.program.start(["sh", "-c", "stty size; echo done; exit 4"])
    host.program.running?.should be_true
    host.run_until { !host.exits.empty? }
    host.output.to_s.should eq "5 30\r\ndone\r\n"
    host.exits.map(&.try(&.exit_code)).should eq [4]
    host.program.status.try(&.exit_code).should eq 4
    host.program.running?.should be_false
    host.program.start(["echo", "again"])
    host.run_until { host.exits.size == 2 }
    host.output.to_s.should end_with "again\r\n"
  end

  it "follows the terminal's size and takes input" do
    host = Host.new
    host.program.start(["sh", "-c", "echo up; read a; stty size; read b; echo $a $b"])
    host.run_until { host.output.to_s.includes?("up") }
    host.surface.resize(40, 9)
    host.program.write("one\r")
    host.run_until { host.output.to_s.includes?("9 40") }
    host.program.write("two\r")
    host.run_until { !host.exits.empty? }
    host.output.to_s.should contain "one two"
  end

  it "tells which program reads the keyboard" do
    host = Host.new
    seen = [] of Array(String)?
    host.program.on_foreground { |foreground| seen << foreground.try(&.argv) }
    host.program.start(["sh", "-c", "echo up; exec sleep 30"])
    host.run_until { seen.includes?(["sleep", "30"]) }
    host.program.stop
    host.run_until { !host.exits.empty? }
    seen.last.should be_nil
  end

  it "hands a program off to another image of the process" do
    old = Host.new
    old.program.hand_off.should be_nil
    old.program.start(["sh", "-c", "read a; echo got $a; exit 3"])
    fd, pid = old.program.hand_off.not_nil!
    (LibC.fcntl(fd, LibC::F_GETFD) & LibC::FD_CLOEXEC).should eq 0
    pid.should eq old.program.pty.pid
    host = Host.new
    host.program.adopt(fd, pid)
    (LibC.fcntl(fd, LibC::F_GETFD) & LibC::FD_CLOEXEC).should eq LibC::FD_CLOEXEC
    expect_raises(IO::Error) { host.program.adopt(fd, pid) }
    host.program.write("x\r")
    host.run_until { !host.exits.empty? }
    host.output.to_s.should contain "got x"
    host.exits.map(&.try(&.exit_code)).should eq [3]
  end

  it "kills a program that ignores the hangup" do
    host = Host.new
    host.program.start(["sh", "-c", "trap '' HUP; echo up; while :; do sleep 0.05; done"])
    host.run_until { host.output.to_s.includes?("up") }
    host.program.stop(50.milliseconds)
    host.run_until { !host.exits.empty? }
    host.exits[0].try(&.exit_signal?).should eq Signal::KILL
  end
end
