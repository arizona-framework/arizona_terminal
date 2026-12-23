-module(arizona_term_farewell).
-include_lib("arizona/include/arizona_stateful.hrl").
-include("arizona_terminal.hrl").
-export([mount/1, render/1, handle_event/3, handle_info/2, handle_drain/2, unmount/1]).

%% A `?terminal` view that says goodbye as it stops: a drain logs a last line and
%% ends the live process, so its transport handles that push once the view is gone.
%% The key `x` has it end its own page with `arizona_live:disconnect/2`.
%% `drain_on_mount` has the view drain itself before anything has rendered it, and
%% `raise_on_unmount` has its cleanup raise. A `mount_gate` counter lets that many mounts
%% through, and the next one raises.

-spec mount(az:bindings()) -> az:mount_ret().
mount(Bindings) ->
    ok = pass_gate(maps:get(mount_gate, Bindings, undefined)),
    ok = maybe_drain(maps:get(drain_on_mount, Bindings, false)),
    {
        #{
            id => ~"farewell",
            count => 0,
            raise_on_unmount => maps:get(raise_on_unmount, Bindings, false)
        },
        #{}
    }.

-spec render(az:bindings()) -> az:template().
render(Bindings) ->
    ?terminal({line, [], [~"count ", ?get(count)]}).

-spec handle_event(az:event_name(), az:event_payload(), az:bindings()) ->
    az:handle_event_ret().
handle_event(~"key", #{~"key" := ~"x"}, Bindings) ->
    ok = arizona_live:disconnect(self(), [arizona_term_demo_effects:log(~"goodbye")]),
    {count(Bindings), #{}, []};
handle_event(~"key", _Payload, Bindings) ->
    {count(Bindings), #{}, []}.

-spec handle_info(term(), az:bindings()) -> az:handle_info_ret().
handle_info(tick, Bindings) ->
    {count(Bindings), #{}, [arizona_term_demo_effects:log(~"tick")]};
handle_info({log, Line}, Bindings) ->
    {Bindings, #{}, [arizona_term_demo_effects:log(Line)]};
handle_info(arizona_connected, Bindings) ->
    {Bindings, #{}, []}.

-spec handle_drain(integer(), az:bindings()) -> az:handle_drain_ret().
handle_drain(_Deadline, Bindings) ->
    {stop, Bindings, [arizona_term_demo_effects:log(~"goodbye")]}.

-spec unmount(az:bindings()) -> az:unmount_ret().
unmount(#{raise_on_unmount := false}) ->
    ok.

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

count(#{count := Count} = Bindings) ->
    Bindings#{count => Count + 1}.

pass_gate(undefined) ->
    ok;
pass_gate(Gate) ->
    ok = counters:sub(Gate, 1, 1),
    true = counters:get(Gate, 1) >= 0,
    ok.

maybe_drain(true) ->
    self() ! {arizona_drain, 0},
    ok;
maybe_drain(false) ->
    ok.
