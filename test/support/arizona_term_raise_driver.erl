-module(arizona_term_raise_driver).
-moduledoc """
A terminal driver whose `keys/2` raises on `k` and whose `paint/3` raises on any effect.
Started with `bad_teardown`, its `teardown/1` raises too. With `bad_keys`, `keys/2`
answers `k` with something that is no key result, and with `bad_paint` or
`bad_first_paint`, `paint/3` answers an effect or the first frame with something that is
no paint.

Proves a session restores the terminal when its driver raises. Every other callback
falls back to `m:arizona_terminal_default_driver`.
""".
-behaviour(arizona_terminal_driver).

-export([init/1]).
-export([keys/2]).
-export([paint/3]).
-export([teardown/1]).

-spec init(Mode) -> Mode when Mode :: [] | bad_teardown | bad_keys | bad_paint | bad_first_paint.
init(Mode) -> Mode.

-spec keys(binary(), State) -> {[] | stop, State}.
keys(~"k", bad_keys) ->
    {stop, bad_keys};
keys(Bytes, State) when Bytes =/= ~"k" ->
    {[], State}.

-spec paint(binary(), [arizona_effect:cmd()], State) -> {iodata(), continue, State}.
paint(Frame, [], bad_first_paint) ->
    {Frame, carry_on, bad_first_paint};
paint(Frame, [], State) ->
    {Frame, continue, State};
paint(Frame, _Effects, bad_paint) ->
    {Frame, carry_on, bad_paint}.

-doc "A recognizable marker so a test can prove the teardown was emitted.".
-spec teardown(term()) -> iodata().
teardown(State) when State =/= bad_teardown ->
    ~"raise-driver-teardown".
