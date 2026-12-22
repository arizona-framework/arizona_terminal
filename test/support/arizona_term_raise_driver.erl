-module(arizona_term_raise_driver).
-moduledoc """
A terminal driver whose `keys/2` raises on `k` and whose `paint/3` raises on any effect.

Proves a session restores the terminal when its driver raises. Every other callback
falls back to `m:arizona_terminal_default_driver`.
""".
-behaviour(arizona_terminal_driver).

-export([keys/2]).
-export([paint/3]).
-export([teardown/1]).

-spec keys(binary(), State) -> {[], State}.
keys(Bytes, State) when Bytes =/= ~"k" ->
    {[], State}.

-spec paint(binary(), [], State) -> {iodata(), continue, State}.
paint(Frame, [], State) ->
    {Frame, continue, State}.

-doc "A recognizable marker so a test can prove the teardown was emitted.".
-spec teardown(term()) -> iodata().
teardown(_State) ->
    ~"raise-driver-teardown".
