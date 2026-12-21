# Shell integration

Shells mark where prompts, command lines and output start, and how commands
end. The calls are methods of `Terminal`.

| Sequence                 | Form                                       | Call                                      |
|--------------------------|--------------------------------------------|-------------------------------------------|
| OSC 133 A, OSC 633 A     | `OSC 133 ; A ST`                           | `mark_prompt`                             |
| OSC 133 A `k=s`, P `k=s` | `OSC 133 ; P ; k=s ST`                     | `mark_prompt(continuation: true)`         |
| OSC 133 C, OSC 633 C     | `OSC 133 ; C ; cmdline_url=… ST`           | `mark_output(command_line)`               |
| OSC 633 E                | `OSC 633 ; E ; COMMAND LINE ST`            | the command line of the next `mark_output` |
| OSC 133 D, OSC 633 D     | `OSC 133 ; D ; 0 ST`                       | `mark_command_finished(exit_code)`        |
| OSC 1337 SetMark         | `OSC 1337 ; SetMark ST`                    | `set_mark`                                |

```crystal
term.mark_prompt
term.write("$ ")
term.mark_output("ls -l")
term.write("total 0\n")
term.mark_command_finished(0)

term.command_line        # => "ls -l"
term.last_command_output # => "total 0\n"
term.scroll_to_prompt(-1)
term.scroll_to_mark(-1)
term.cell(0, 0).mark     # => LineMark::Prompt
```

- `mark_prompt` emits `Event::Prompt`, `mark_command_finished` emits
  `Event::CommandFinished` with the exit code and command line. Your app acts on
  them; see [The host](../host.md).
- A command that failed marks its prompt so (`LineMark::Failed`).
- OSC 133 B (end of the prompt) needs no call.
- Clicks in the prompt (`click_events=`) are `tesserula/vt`'s
  (`Emulator#click_prompt`).

Back to [Protocols](../protocols.md).
