require "spec"
require "../../src/tesserula/program"

private alias PTY = Tesserula::PTY

private def output(pty : PTY) : String
  buffer = Bytes.new(1024)
  String.build do |io|
    while (count = pty.read(buffer)) > 0
      io.write(buffer[0, count])
    end
  end
end

describe PTY do
  it "runs a program at the given size and reaps it" do
    pty = PTY.new.spawn(["sh", "-c", "stty size; echo $TERM $TERM_PROGRAM; exit 3"], cols: 33, rows: 7)
    output(pty).should eq "7 33\r\ndumb tesserula\r\n"
    pty.wait.try(&.exit_code).should eq 3
    pty.close
  end

  it "passes input to the program" do
    pty = PTY.new.spawn(["sh", "-c", "read line; echo got:$line"])
    pty.write("abc\r".to_slice)
    output(pty).should contain "got:abc"
    pty.wait
    pty.close
  end

  it "reports the foreground process, its command line and directory" do
    dir = File.realpath(Dir.tempdir)
    pty = PTY.new.spawn(["sleep", "5"], dir: dir)
    100.times do
      break if pty.foreground_argv == ["sleep", "5"]
      sleep 10.milliseconds
    end
    pty.foreground_argv.should eq ["sleep", "5"]
    pty.foreground_cwd.should eq dir
    pty.close
    pty.wait
    pty.foreground_pid.should be_nil
    PTY.process_argv(Int32::MAX).should be_nil
  end
end
