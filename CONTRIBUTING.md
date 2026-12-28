# Contributing to arizona_terminal

How to report a bug, request a feature and submit your changes is in the
[contributing guide of arizona-framework](https://github.com/arizona-framework/.github/blob/main/CONTRIBUTING.md).
This page has what is special here.

## Setup

See `.tool-versions` for the required Erlang/OTP and rebar3 versions
(install via [mise](https://mise.jdx.dev/) or
[asdf](https://asdf-vm.com/)).

```bash
git clone https://github.com/arizona-framework/arizona_terminal.git
cd arizona_terminal
make compile
```

## Workflow

Run these before every commit and before pushing:

- **`make check`** -- checks the formatting, and runs elvis, xref, hank and
  dialyzer. CI runs the same command.
- **`make test`** -- runs the Common Test suites, as CI does. `make cover`
  runs them and fails if line coverage drops below 80 %.

`make term-demo` shows a live view in your terminal, and `make ssh-server`
with `make ssh-client` the same view over SSH. See the `Makefile` for the
other targets.
