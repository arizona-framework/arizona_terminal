-module(arizona_term_raise_driver).
-moduledoc """
A terminal driver whose `keys/2` raises on `k` and whose `paint/3` raises on any effect.
Started with `bad_teardown`, its `teardown/1` raises too; with `bad_paint`, `paint/3`
answers an effect with something that is no paint.

Proves a session restores the terminal when its driver raises. Every other callback
falls back to `m:arizona_terminal_default_driver`.
""".
-behaviour(arizona_terminal_driver).

-export([init/1]).
-export([keys/2]).
-export([paint/3]).
-export([teardown/1]).

-spec init(Mode) -> Mode when Mode :: [] | bad_teardown | bad_paint.
init(Mode) -> Mode.

-spec keys(binary(), State) -> {[], State}.
keys(Bytes, State) when Bytes =/= ~"k" ->
    {[], State}.

-spec paint(binary(), [arizona_effect:cmd()], State) -> {iodata(), continue, State}.
paint(Frame, [], State) ->
    {Frame, continue, State};
paint(Frame, _Effects, bad_paint) ->
    {Frame, carry_on, bad_paint}.

-doc "A recognizable marker so a test can prove the teardown was emitted.".
-spec teardown(term()) -> iodata().
teardown(State) when State =/= bad_teardown ->
    ~"raise-driver-teardown".
