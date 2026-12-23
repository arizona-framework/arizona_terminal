-module(arizona_term_output_driver).
-moduledoc """
A terminal driver that answers with the output a key asks for, for what a transport does
with output it cannot write.

`j` paints a term that is no output, `l` a mix of a Latin-1 byte and a code point above
255, which no encoding fits, and `e` one that is valid only as code points. `t` stops
with a teardown that is no output, and `b` paints one with that teardown to follow. `p`
is no event, but has the next push painted as `j` does. Keys that start with `n` are
read as a number, which raises, and ones that start with `i` raise an error whose own
text holds them. The setup is the `output_driver_setup` env of the `arizona_terminal`
application. Every other key is an event for the view.
""".
-behaviour(arizona_terminal_driver).

-export([init/1]).
-export([keys/2]).
-export([paint/3]).
-export([setup/1]).
-export([teardown/1]).
-export([format_error/2]).

-type state() :: #{paint => term(), number => integer(), teardown := term()}.

-spec init([]) -> state().
init([]) ->
    #{teardown => ~"output-driver-teardown"}.

-spec keys(binary(), state()) -> {[arizona_terminal_driver:command()], state()}.
keys(~"t", State) ->
    {[stop], State#{teardown => [junk]}};
keys(~"b", State) ->
    {[event()], State#{paint => [junk], teardown => [junk]}};
keys(~"j", State) ->
    {[event()], State#{paint => [junk]}};
keys(~"p", State) ->
    {[], State#{paint => [junk]}};
keys(~"l", State) ->
    {[event()], State#{paint => [<<233>>, 8364]}};
keys(~"e", State) ->
    {[event()], State#{paint => [<<"P">>, 8364]}};
keys(<<"n", Number/binary>>, State) ->
    {[event()], State#{number => binary_to_integer(Number)}};
keys(<<"i", _/binary>> = Keys, _State) ->
    erlang:error(bad_keys, none, [{error_info, #{module => ?MODULE, cause => Keys}}]);
keys(_Bytes, State) ->
    {[event()], State}.

-spec paint(binary(), [arizona_effect:cmd()], state()) -> {term(), continue, state()}.
paint(_Frame, _Effects, #{paint := Output} = State) ->
    {Output, continue, maps:remove(paint, State)};
paint(Frame, _Effects, State) ->
    {Frame, continue, State}.

-spec setup(state()) -> {term(), state()}.
setup(State) ->
    {application:get_env(arizona_terminal, output_driver_setup, io_ansi:cursor_hide()), State}.

-spec teardown(state()) -> term().
teardown(#{teardown := Output}) ->
    Output.

%% What `erl_error` adds to the error of an `i` key.
-spec format_error(term(), [tuple()]) -> #{general := binary()}.
format_error(bad_keys, [{_Mod, _Fun, _Arity, Info} | _]) ->
    #{cause := Keys} = proplists:get_value(error_info, Info),
    #{general => Keys}.

event() ->
    {event, ~"key", #{}}.
