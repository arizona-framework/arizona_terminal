# Changelog

## Unreleased

- Extracted from `arizona` as its own package.
- A `?terminal` template that does not compile is explained in the terminal's own terms, naming
  `line` and `col` rather than HTML elements.
- `arizona_terminal_effect` declares itself a command builder: one of its commands written in an
  `?html` or `?json` event attribute is refused at compile time, and one in a frame's content at
  compile time or as the frame renders.
- `arizona_live:disconnect/2` ends a terminal session: its effects are painted and the terminal is
  restored.
- A live view that stops by itself, such as on a drain, no longer crashes its terminal session:
  its last effects are painted and the terminal is restored.
- `arizona_terminal_tty:start/3` returns to its caller when the session ends, instead of killing
  it, and leaves nothing of the session in its mailbox.
- The terminal is restored when the input ends, when a dev reload cannot mount the view, and when
  the driver raises or paints something the terminal refuses. A driver whose own `teardown/1`
  fails still gets its user the cursor back.
- Over SSH, a driver callback that returns something that is no output ends its own channel, with
  the terminal restored and a `{bad_output, Output}` error, instead of the client's whole
  connection. An error that ends a channel as it handles a key or mounts the view is now logged,
  by its kind and place: its values may hold what the user typed.
- An SSH client that takes longer than 5 seconds to accept a frame has its channel closed,
  instead of blocking it, or its connection when the socket itself is blocked. A `send_timeout`
  in `daemon_opts` changes the limit.
