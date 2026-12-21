require "spec"
require "file_utils"
require "../../src/tesserula/program"

private alias Resume = Tesserula::Resume

private UUID = "015d1c2a-1111-2222-3333-444455556666"

# A directory with an executable named `codex` that sleeps.
private def with_codex(& : String ->) : Nil
  dir = File.tempname("tesserula-resume")
  Dir.mkdir(dir)
  File.write("#{dir}/codex", "#!/bin/sh\nsleep 30\n", 0o755)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe Resume::Records do
  it "keeps what a program reports and rebuilds its command" do
    with_codex do |dir|
      pty = Tesserula::PTY.new.spawn(["#{dir}/codex"], dir: "/", env: {"PATH" => "#{dir}:/usr/bin:/bin"})
      pid = pty.pid.not_nil!
      100.times { break if Tesserula::PTY.process_argv(pid).try(&.includes?("#{dir}/codex")); sleep 10.milliseconds }
      records = Resume::Records.new(pid)
      changes = [] of Resume::Change
      records.on_change { |_, change| changes << change }
      records.report(pid, ["codex", "resume", UUID], "/tmp").should be_true
      record = records.latest.not_nil!
      {record.first, record.directory}.should eq({true, "/tmp"})
      records.verdict(record).argv.should eq ["#{dir}/codex", "resume", UUID]
      records.verdict(record.copy_with(tried: true)).reason.should eq Resume::Refusal::AlreadyTried
      records.verdict(record.copy_with(cwd: "/nowhere")).reason.should eq Resume::Refusal::DirMissing
      records.verdict(record.copy_with(cwd: dir)).reason.should eq Resume::Refusal::ProgramInDir
      records.verdict(record.copy_with(path: "/bin")).reason.should eq Resume::Refusal::ProgramNotFound
      Resume::Record.from_json(record.to_json).should eq record
      taken = Resume::Records.new(pid)
      taken.restore([record.copy_with(tried: true)])
      taken.to_a.should eq [record.copy_with(tried: true)]

      records.report(pid, ["../codex"]).should be_false
      records.latest.should be_nil
      records.report(pid, ["codex", "resume", UUID]).should be_true
      pty.close
      Process.signal(Signal::KILL, pid)
      pty.wait
      records.to_a.size.should eq 1
      records.grace = 0.seconds
      records.to_a.should be_empty
      changes.should eq [Resume::Change::Reported, Resume::Change::Cleared, Resume::Change::Reported, Resume::Change::Ended]
    end
  end

  it "refuses processes of another terminal" do
    pty = Tesserula::PTY.new.spawn(["sleep", "30"])
    records = Resume::Records.new(pty.pid)
    records.report(Process.pid.to_i32, ["vim"]).should be_false
    records.report(Int32::MAX, ["vim"]).should be_false
    pty.close
    pty.wait
  end
end
