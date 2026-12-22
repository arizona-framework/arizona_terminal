# Changelog

## Unreleased

- Extracted from `arizona` as its own package.
- A live view that stops by itself, such as on a drain, no longer crashes its terminal session:
  its last effects are painted and the terminal is restored.
- `arizona_terminal_tty:start/3` returns to its caller when the session ends, instead of killing
  it, and leaves nothing of the session in its mailbox.
- The terminal is restored when the input ends, when a dev reload cannot mount the view, and when
  the driver raises or paints something the terminal refuses.
- An SSH client that takes longer than 5 seconds to accept a frame has its channel closed,
  instead of blocking it, or its connection when the socket itself is blocked. A `send_timeout`
  in `daemon_opts` changes the limit.
