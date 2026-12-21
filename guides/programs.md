# Programs

`require "tesserula/program"` runs a program on a pseudo-terminal as large as
a terminal. tesserula does not read what the program writes: hand it to the
terminal yourself, or let `Tesserula::VT::Runner` read the escape sequences
and make the calls of [Protocols](protocols.md); see [Escape sequences](vt.md).

```crystal
require "tesserula"
require "tesserula/program"
require "tesserula/window"

surface = Tesserula::Grid::Surface.new
view = Tesserula::Terminal::View.new(surface.root)
program = Tesserula::Program.new(view)
program.on_output { |bytes| view.terminal.write(String.new(bytes).scrub) }
program.on_exit { |status| view.terminal.write("exit #{status.try(&.exit_code)}\n") }
surface.root.on(Tesserula::Grid::Event::Text) { |ev| program.write(ev.text) }
surface.root.focus
program.start(["sh"])

window = Tesserula::Window.new(surface)
window.serve(view)
window.run
```

- `start` runs the user's shell without *argv*. `TERM` is `dumb` unless you
  pass `term:`; pass the one whose escape sequences you read. The program also
  gets `TERM_PROGRAM=tesserula`.
- Handlers run on the thread of the surface. Output may end inside a
  character: a reader of escape sequences has to keep the rest for the next
  call.
- The pseudo-terminal takes the size of the terminal whenever the view resizes
  it.
- `foreground` and `on_foreground` tell which program reads the keyboard: its
  process id, command line and directory.
- `stop` sends `SIGHUP`, then `SIGKILL` after *grace*. `on_exit` comes once the
  program ended and all it wrote was handed on.
- `Tesserula::PTY` is the pseudo-terminal without a terminal: spawn, read,
  write, resize, and the keys that send signals.

## Starting programs again

Programs such as `claude` or `codex` can report the command that resumes them
(OSC 7577). `Resume::Records` keeps those reports while their programs run,
and `Resume::Rules` says which ones to trust:

```crystal
records = Tesserula::Resume::Records.new(program.pty.pid)
records.report(pid, ["codex", "resume", session_id], cwd)
if record = records.latest
  verdict = records.verdict(record)
  argv = verdict.argv
  program.start(argv, dir: record.directory) if argv && verdict.trusted?
end
```

- `report` refuses processes of other users, processes outside the tree of the
  leader and processes on another terminal line. Check the signature of the
  report before: `tesserula/vt` does.
- A record outlives its program by `grace`, so the records of a terminal that
  shuts down are still there to save.
- `Rules.builtin` knows a few programs; add your own with `<<`.
