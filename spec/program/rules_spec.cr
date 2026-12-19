require "spec"
require "file_utils"
require "../../src/tesserula/program"

private alias T = Tesserula::Resume
private alias R = T::Rules

private UUID = "015d1c2a-1111-2222-3333-444455556666"

private def rules : R
  R.builtin
end

describe T::Rules do
  it "has the seven built-in rules" do
    rules.rules.keys.sort!.should eq %w(claude codex copilot crush gemini opencode pi)
  end

  it "rebuilds the command from the rule, keeping listed flags of the launch" do
    v = rules.check(["claude", "--resume", UUID], ["claude", "--model", "opus", "-c", "--dangerously-skip-permissions"], "/tmp", "bash")
    v.trusted?.should be_true
    v.rule.should eq "claude"
    v.argv.should eq ["claude", "--resume", UUID, "--model", "opus", "--dangerously-skip-permissions"]
  end

  it "keeps flag values given with = and every value of a many flag" do
    v = rules.check(["claude", "--resume", UUID], ["claude", "--model=opus", "--add-dir", "/a", "/b", "--verbose"], nil, "zsh")
    v.argv.should eq ["claude", "--resume", UUID, "--model", "opus", "--add-dir", "/a", "/b", "--verbose"]
  end

  it "looks past an interpreter" do
    v = rules.check(["claude", "--resume", UUID], ["node", "/usr/lib/node_modules/claude", "--ide"], nil, "bash")
    v.argv.should eq ["claude", "--resume", UUID, "--ide"]
  end

  it "gives the reason a program is not trusted" do
    {
      {["vi"], ["vi"], "bash", T::Refusal::NoRule},
      {["claude", "--resume", "nope"], ["claude"], "bash", T::Refusal::NoRule},
      {["claude", "--resume", UUID], ["claude", "-p", "x"], "bash", T::Refusal::FlagNotListed},
      {["claude", "--resume", UUID], ["claude", "--bogus"], "bash", T::Refusal::FlagNotListed},
      {["claude", "--resume", UUID], ["claude", "--model"], "bash", T::Refusal::FlagValue},
      {["claude", "--resume", UUID], ["claude", "--ide=1"], "bash", T::Refusal::FlagValue},
      {["claude", "--resume", UUID], ["claude", "mcp"], "bash", T::Refusal::WordExcepted},
      {["claude", "--resume", UUID], ["claude"], "tmux", T::Refusal::Wrapped},
      {["claude", "--resume", UUID], ["evil"], "bash", T::Refusal::ProgramDiffers},
      {["claude", "--resume", UUID], nil, "bash", T::Refusal::LaunchUnreadable},
      {["claude", "--resume", UUID, "--x"], ["claude"], "bash", T::Refusal::FlagsDiffer},
    }.each do |argv, launch, parent, reason|
      v = rules.check(argv, launch, "/tmp", parent)
      v.trusted?.should be_false
      v.reason.should eq reason
    end
  end

  it "trusts a rule without flags without reading the launch" do
    rules.check(["codex", "resume", UUID], nil, "/tmp", "bash").argv.should eq ["codex", "resume", UUID]
    rules.check(["opencode", "--session", "ses_01"], nil, "/tmp", nil).argv.should eq ["opencode", "--session", "ses_01"]
  end

  it "limits a rule to its directories" do
    r = R.new([R::Rule.new("codex", ["codex", "resume", R::Match.new(:uuid)] of R::Word, dir: ["/srv/code"])])
    r.check(["codex", "resume", UUID], nil, "/srv/code", nil).trusted?.should be_true
    r.check(["codex", "resume", UUID], nil, "/srv/code/a", nil).trusted?.should be_true
    r.check(["codex", "resume", UUID], nil, "/srv/codex", nil).reason.should eq T::Refusal::DirNotAllowed
    r.check(["codex", "resume", UUID], nil, nil, nil).reason.should eq T::Refusal::DirNotAllowed
  end

  it "matches ids, names and prefixes" do
    r = R.new([R::Rule.new("x", ["x", R::Match.new(:id, "s-"), R::Match.new(:name)] of R::Word)])
    r.check(["x", "s-abc_1", "notes.md"], nil, nil, nil).argv.should eq ["x", "s-abc_1", "notes.md"]
    r.check(["x", "abc", "notes.md"], nil, nil, nil).trusted?.should be_false
    r.check(["x", "s-abc", "-n"], nil, nil, nil).trusted?.should be_false
    r.check(["x", "s-abc", "a/b"], nil, nil, nil).trusted?.should be_false
  end

  it "detects a foreground command and rebuilds it" do
    Dir.mkdir_p(dir = File.join(Dir.tempdir, "asekii-rr-#{Process.pid}"))
    File.write(file = File.join(dir, "n.md"), "")
    r = R.new([
      R::Rule.new("nvim", ["nvim", R::Match.new(:under, dir: dir)] of R::Word, {"-R" => R::Flag.new(:keep)}, detect: true),
      R::Rule.new("top", ["top"] of R::Word, detect: true, run: ["htop"]),
    ])
    r.detect(["nvim", "-R", file], "/").argv.should eq ["nvim", file, "-R"]
    r.detect(["nvim", "n.md"], dir).argv.should eq ["nvim", "n.md"]
    r.detect(["nvim", dir], "/").trusted?.should be_false
    r.detect(["nvim", "#{dir}/../etc"], "/").trusted?.should be_false
    r.detect(["nvim", file, "x"], "/").reason.should eq T::Refusal::ExtraArgument
    r.detect(["nvim", "-x", file], "/").reason.should eq T::Refusal::FlagNotListed
    r.detect(["top"], nil).argv.should eq ["htop"]
    rules.detect(["claude", "--resume", UUID], nil).trusted?.should be_false
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end

# Makes an executable `codex` in a new directory under *dir* and returns
# that directory.
private def fake_codex(dir : String) : String
  bin = File.join(dir, "bin")
  Dir.mkdir_p(bin)
  File.write(File.join(bin, "codex"), "#!/bin/sh\n")
  File.chmod(File.join(bin, "codex"), 0o755)
  bin
end

describe Tesserula::Resume do
  it "trusts the wrappers it names as it trusts a shell" do
    R.builtin.check(["claude", "--resume", UUID], ["claude"], "/tmp", "bili").reason.should eq T::Refusal::Wrapped
    rules = R.new(R.builtin_rules, wrappers: ["bili"])
    rules.wrappers.should eq Set{"bili"}
    rules.check(["claude", "--resume", UUID], ["claude"], "/tmp", "bili").trusted?.should be_true
    rules.check(["claude", "--resume", UUID], ["claude"], "/tmp", "tmux").reason.should eq T::Refusal::Wrapped
  end

  it "names a process by its program, or the script an interpreter runs" do
    R.process_name(["node", "/run/user/1000/fnm/bin/bili", "claude"]).should eq "bili"
    R.process_name(["/usr/bin/python3", "-m", "x"]).should eq "python3"
    R.process_name(["-bash"]).should eq "bash"
    R.process_name(["/bin/zsh", "-l"]).should eq "zsh"
    R.process_name([] of String).should be_nil
  end

  it "takes the terminal as the parent of its first process" do
    t = T::Records.new
    dir = File.tempname("resume")
    bin = fake_codex(dir)
    rec = T::Record.new(1, 0_i64, ["codex", "resume", UUID], "/tmp", launch: ["codex"], parent: "asekii", path: bin)
    t.verdict(rec).reason.should eq T::Refusal::Wrapped
    first = rec.copy_with(first: true)
    expected = LibC.getuid == 0 ? T::Refusal::Root : nil
    t.verdict(first).reason.should eq expected
    t.verdict(first).argv.should eq(expected ? nil : ["#{bin}/codex", "resume", UUID])
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  it "runs the reported executable, or the name found in the program's PATH, never a bare name" do
    next if LibC.getuid == 0
    t = T::Records.new
    dir = File.tempname("resume")
    bin = fake_codex(dir)
    rec = T::Record.new(1, 0_i64, ["codex", "resume", UUID], "/tmp", parent: "bash", path: "rel:#{bin}")
    t.verdict(rec).argv.should eq ["#{bin}/codex", "resume", UUID]
    t.verdict(rec.copy_with(argv: ["#{bin}/codex", "resume", UUID], path: nil)).argv.not_nil!.first.should eq "#{bin}/codex"
    t.verdict(rec.copy_with(argv: ["#{dir}/codex", "resume", UUID])).reason.should eq T::Refusal::ProgramNotFound
    t.verdict(rec.copy_with(path: "/nonexistent")).reason.should eq T::Refusal::ProgramNotFound
    t.verdict(rec.copy_with(cwd: bin)).reason.should eq T::Refusal::ProgramInDir
    t.verdict(rec.copy_with(cwd: "#{dir}/gone")).reason.should eq T::Refusal::DirMissing
  ensure
    FileUtils.rm_rf(dir) if dir
  end
end
