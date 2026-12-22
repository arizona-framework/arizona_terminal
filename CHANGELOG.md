# Changelog

## Unreleased

- Extracted from `arizona` as its own package.
- A live view that stops by itself, such as on a drain, no longer crashes its terminal session:
  its last effects are painted and the terminal is restored.
- `arizona_terminal_tty:start/3` returns to its caller when the session ends, instead of killing
  it, and leaves nothing of the session in its mailbox.
- The terminal is restored when the input ends, and when a dev reload cannot mount the view.
- An SSH client that takes longer than 5 seconds to accept a frame has its channel closed,
  instead of blocking it.
