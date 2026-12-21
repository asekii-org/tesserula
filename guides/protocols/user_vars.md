# User variables and badge

iTerm2 lets programs set named variables and a badge over the terminal. The
calls are methods of `Terminal`.

| Sequence                     | Form                                              | Call                       |
|------------------------------|---------------------------------------------------|----------------------------|
| OSC 1337 SetUserVar          | `OSC 1337 ; SetUserVar=NAME=BASE64 ST`, no `=BASE64` unsets | `set_user_var(name, value)` |
| OSC 1337 SetBadgeFormat      | `OSC 1337 ; SetBadgeFormat=BASE64 ST`             | `badge=`                   |
| OSC 1337 ReportVariable      | `OSC 1337 ; ReportVariable=BASE64 NAME ST`        | `user_vars`                |

```crystal
term.set_user_var("branch", "main")
term.user_vars # => {"branch" => "main"}
term.set_user_var("branch", nil)
term.badge = "\\(user.branch)"
```

- `set_user_var` emits `Event::UserVar`, `badge=` emits `Event::Badge` with the
  format as given. Your app acts on both; see [The host](../host.md).
- `tesserula/vt` answers ReportVariable for `user.*`, `session.columns`,
  `session.rows` and `session.path`.

Back to [Protocols](../protocols.md).
