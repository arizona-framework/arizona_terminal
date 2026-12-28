-module(arizona_terminal_tty_SUITE).
-include_lib("stdlib/include/assert.hrl").

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).
-export([serve_reaps_view_and_reader_on_eof/1]).
-export([serve_quits_on_stop_key/1]).
-export([serve_loops_through_multiple_keys/1]).
-export([serve_handles_push_then_eof/1]).
-export([serve_quits_on_push_quit_effect/1]).
-export([serve_exits_on_linked_death/1]).
-export([serve_tolerates_dead_view/1]).
-export([serve_paints_pushes_of_stopped_view/1]).
-export([serve_paints_effects_of_disconnected_view/1]).
-export([serve_answers_key_that_disconnects/1]).
-export([serve_survives_key_to_stopped_view/1]).
-export([serve_survives_view_stopping_under_a_key/1]).
-export([serve_paints_farewell_of_view_stopped_at_mount/1]).
-export([serve_repaints_latest_frame_of_stopped_view/1]).
-export([serve_survives_raising_unmount/1]).
-export([serve_leaves_nothing_to_its_caller/1]).
-export([serve_ignores_normal_exit_of_other_process/1]).
-export([serve_restores_terminal_on_eof/1]).
-export([failed_reload_mount_restores_terminal/1]).
-export([serve_ends_on_normal_exit_of_view/1]).
-export([serve_ends_on_exit_of_reader/1]).
-export([failed_start_leaves_nothing/1]).
-export([failed_output_stops_view/1]).
-export([quit_on_reload_stops_view/1]).
-export([raising_driver_restores_terminal/1]).
-export([raising_teardown_keeps_the_first_exception/1]).
-export([bad_paint_restores_terminal/1]).
-export([bad_keys_restores_terminal/1]).
-export([bad_first_paint_writes_nothing/1]).
-export([refused_output_restores_terminal/1]).
-export([ended_output_is_not_written_again/1]).
-export([failed_start_leaves_no_reload/1]).
-export([serve_forwards_wide_codepoint_list/1]).
-export([serve_remounts_on_reload/1]).
-export([serve_ignores_reload_without_reloader/1]).

%% arizona_terminal_tty is a thin local-TTY transport over arizona_terminal_session:
%% start/3 enters raw mode (needs a real controlling TTY) and serve/2 runs the event
%% loop, reaping the session's live view and the input reader on *every* exit path.
%%
%% Only serve/2 is transport-testable without a TTY (the module exports it for exactly
%% that). These cases drive serve/2 directly with pre-seeded loop messages and assert
%% the loop's dispatch (key/push/EXIT), its quit-vs-continue verdicts, and the reaping
%% guarantee. The byte decoding the review flagged (split escapes, multibyte UTF-8, C0
%% control bytes) is not this module's job -- it forwards raw reads to the session's
%% driver -- and is covered by arizona_terminal_io_SUITE.

all() ->
    [
        serve_reaps_view_and_reader_on_eof,
        serve_quits_on_stop_key,
        serve_loops_through_multiple_keys,
        serve_handles_push_then_eof,
        serve_quits_on_push_quit_effect,
        serve_exits_on_linked_death,
        serve_tolerates_dead_view,
        serve_paints_pushes_of_stopped_view,
        serve_paints_effects_of_disconnected_view,
        serve_answers_key_that_disconnects,
        serve_survives_key_to_stopped_view,
        serve_survives_view_stopping_under_a_key,
        serve_paints_farewell_of_view_stopped_at_mount,
        serve_repaints_latest_frame_of_stopped_view,
        serve_survives_raising_unmount,
        serve_leaves_nothing_to_its_caller,
        serve_ignores_normal_exit_of_other_process,
        serve_restores_terminal_on_eof,
        failed_reload_mount_restores_terminal,
        serve_ends_on_normal_exit_of_view,
        serve_ends_on_exit_of_reader,
        failed_start_leaves_nothing,
        failed_output_stops_view,
        quit_on_reload_stops_view,
        raising_driver_restores_terminal,
        raising_teardown_keeps_the_first_exception,
        bad_paint_restores_terminal,
        bad_keys_restores_terminal,
        bad_first_paint_writes_nothing,
        refused_output_restores_terminal,
        ended_output_is_not_written_again,
        failed_start_leaves_no_reload,
        serve_forwards_wide_codepoint_list,
        serve_remounts_on_reload,
        serve_ignores_reload_without_reloader
    ].

init_per_suite(Config) ->
    %% The demo view subscribes to a pubsub channel at mount, so the pg scope must be
    %% running (the arizona app is not started in this suite).
    PubSub = arizona_test_pubsub:start(),
    [{pubsub, PubSub} | Config].

end_per_suite(Config) when is_list(Config) ->
    ok = arizona_test_pubsub:stop(proplists:get_value(pubsub, Config)),
    Config.

%% --------------------------------------------------------------------
%% serve/2 exit paths -- the loop must reap the live view and input reader.
%% --------------------------------------------------------------------

%% eof (stdin closed / a read error) ends the loop; serve/2 reaps both processes.
%% Otherwise the view outlives the transport (keeps ticking, stays subscribed) and the
%% reader stays blocked in io:get_chars, stealing subsequent stdin.
serve_reaps_view_and_reader_on_eof(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    self() ! {term_input, eof},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% A stop-mapping key (Ctrl-D in the demo driver) makes the loop quit; serve/2 reaps on
%% that exit path too. Discriminates the key->stop->quit branch: an unmapped key would
%% continue the loop and never return here.
serve_quits_on_stop_key(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    self() ! {term_input, [4]},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% Two successive key reads must both be applied: the loop has to recurse on the
%% continued session after the first key, not exit. Observed through a capturing Out --
%% the second frame reflects the selection advanced twice (index 0 -> 1 -> 2). If the
%% loop exited after the first key->cont, only one frame would be painted and the
%% second selection assertion would fail.
serve_loops_through_multiple_keys(Config) when is_list(Config) ->
    Self = self(),
    Out = fun(Io) ->
        Self ! {out, iolist_to_binary(Io)},
        ok
    end,
    {ok, Session} = arizona_terminal_session:start(
        arizona_term_demo, #{}, arizona_term_demo_driver, [], Out
    ),
    ViewPid = arizona_terminal_session:pid(Session),
    Reader = spawn(fun() -> timer:sleep(infinity) end),
    RMon = monitor(process, Reader),
    %% Drain the initial paint so only the two key frames remain to collect.
    _Initial = next_out(),
    self() ! {term_input, ~"j"},
    self() ! {term_input, ~"j"},
    self() ! {term_input, eof},
    ok = arizona_terminal_tty:serve(Session, Reader),
    [Frame1, Frame2, _Teardown] = collect_frames(),
    ?assert(contains(Frame1, ~"> Options")),
    ?assert(contains(Frame2, ~"> Send message")),
    ?assert(down_within(RMon, Reader)),
    ?assertNot(is_process_alive(ViewPid)).

%% A push (timer tick / broadcast) repaints and continues the loop; a following eof ends
%% it. Exercises the {arizona_push, _, _, _, _, _} continue branch.
serve_handles_push_then_eof(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    self() !
        {arizona_push, ~"term_demo", [], [arizona_term_demo_effects:log(~"tick")], {[], []}, 0},
    self() ! {term_input, eof},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% A push carrying a quit effect stops the loop just like a stop key: the driver's paint
%% returns `stop`, handle_push returns `quit`, and serve/2 reaps. If the quit verdict
%% were ignored the loop would block on the next receive and serve/2 would never return.
serve_quits_on_push_quit_effect(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    self() ! {arizona_push, ~"term_demo", [], [arizona_term_demo_effects:quit()], {[], []}, 0},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% A linked process death arrives as an {'EXIT', _, _} message (the tty run/3 traps
%% exits); the loop returns and serve/2 reaps both processes. Here the live view is
%% still alive, so serve/2's teardown stops it the normal way.
serve_exits_on_linked_death(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    Dummy = spawn(fun() -> ok end),
    self() ! {'EXIT', Dummy, boom},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% A mid-session view crash: the live view itself dies. Its {'EXIT', _, _} ends the
%% loop, then serve/2's cleanup stops an already-dead view -- arizona_terminal_session:stop/1
%% must swallow the exit:noproc gen_server:stop raises, so serve/2 still returns ok and
%% the reader is reaped. Removing that catch makes serve/2 crash with noproc here.
serve_tolerates_dead_view(Config) when is_list(Config) ->
    Prev = process_flag(trap_exit, true),
    try
        {ok, Session} = arizona_terminal_session:start(
            arizona_term_demo, #{}, arizona_term_demo_driver, [], fun(_Io) -> ok end
        ),
        ViewPid = arizona_terminal_session:pid(Session),
        Reader = spawn(fun() -> timer:sleep(infinity) end),
        RMon = monitor(process, Reader),
        %% Kill the linked view; trapping turns its death into the {'EXIT', ViewPid, _}
        %% the loop consumes, and guarantees it is dead before serve/2's stop_session.
        exit(ViewPid, kill),
        ok = arizona_terminal_tty:serve(Session, Reader),
        ?assertNot(is_process_alive(ViewPid)),
        ?assert(down_within(RMon, Reader))
    after
        process_flag(trap_exit, Prev)
    end.

%% A view that pushes and then stops is gone by the time its pushes are handled. Each is
%% still painted, over the last frame, and the view's 'EXIT' then ends the loop with the
%% terminal restored once.
serve_paints_pushes_of_stopped_view(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, view := ViewPid, reader := Reader} = Fixture) ->
        _Initial = next_out(),
        ViewPid ! {arizona_view, ~"farewell", tick},
        ViewPid ! {arizona_drain, 0},
        ok = await_down(Fixture),
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Ticked, Farewell, Teardown] = collect_frames(),
        ?assert(contains(Ticked, ~"tick")),
        ?assert(contains(Farewell, ~"goodbye")),
        ?assert(contains(Farewell, ~"count 0")),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), Teardown)
    end).

%% `arizona_live:disconnect/2` ends a view as a drain does: its effects are painted over
%% the last frame, with a raising unmount/1 too, and the terminal is restored once. The key
%% behind it is not handled.
serve_paints_effects_of_disconnected_view(Config) when is_list(Config) ->
    ok = lists:foreach(fun disconnect_view/1, [false, true]).

disconnect_view(RaiseOnUnmount) ->
    with_farewell(#{raise_on_unmount => RaiseOnUnmount}, fun(Fixture) ->
        #{session := Session, view := ViewPid, reader := Reader, vmon := VMon} = Fixture,
        _Initial = next_out(),
        ok = arizona_live:disconnect(ViewPid, [arizona_term_demo_effects:log(~"revoked")]),
        receive
            {'DOWN', VMon, process, ViewPid, Reason} ->
                ?assertEqual(RaiseOnUnmount, Reason =/= {shutdown, disconnect})
        after 2000 -> ct:fail(view_still_running)
        end,
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Last, Teardown] = collect_frames(),
        ?assert(contains(Last, ~"revoked")),
        ?assert(contains(Last, ~"count 0")),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), Teardown)
    end).

%% A view may end its own page from a handler: the key is answered first, then the effects
%% are painted, and nothing else ends the loop. The count is not asserted: the view may be
%% gone before the session asks it for the frame.
serve_answers_key_that_disconnects(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, reader := Reader}) ->
        _Initial = next_out(),
        self() ! {term_input, ~"x"},
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Answered, Last, Teardown] = collect_frames(),
        ?assertNot(contains(Answered, ~"goodbye")),
        ?assert(contains(Last, ~"goodbye")),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), Teardown)
    end).

%% A key read queued behind the view's end has no view to reach: the loop goes on to the
%% 'EXIT' instead of raising noproc out of serve/2.
serve_survives_key_to_stopped_view(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, view := ViewPid, reader := Reader} = Fixture) ->
        _Initial = next_out(),
        self() ! {term_input, ~"j"},
        ViewPid ! {arizona_drain, 0},
        ok = await_down(Fixture),
        ok = arizona_terminal_tty:serve(Session, Reader),
        Frames = collect_frames(),
        ?assert(lists:any(fun(Frame) -> contains(Frame, ~"goodbye") end, Frames)),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), lists:last(Frames))
    end).

%% The view stops while the key's call is waiting on it, so the call exits with the view's
%% own reason rather than noproc. The view is suspended until the call is queued behind the
%% drain, which forces that order.
serve_survives_view_stopping_under_a_key(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, view := ViewPid, reader := Reader}) ->
        _Initial = next_out(),
        ok = sys:suspend(ViewPid),
        ViewPid ! {arizona_drain, 0},
        Resumer = spawn_link(fun() -> resume_once_called(ViewPid) end),
        self() ! {term_input, ~"j"},
        ok = arizona_terminal_tty:serve(Session, Reader),
        true = unlink(Resumer),
        Frames = collect_frames(),
        ?assert(lists:any(fun(Frame) -> contains(Frame, ~"goodbye") end, Frames)),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), lists:last(Frames))
    end).

%% A view that stops between its mount and the first paint has no frame yet: the session
%% still starts, so its farewell is painted and the terminal restored.
serve_paints_farewell_of_view_stopped_at_mount(Config) when is_list(Config) ->
    with_farewell(#{drain_on_mount => true}, fun(#{session := Session, reader := Reader}) ->
        ok = arizona_terminal_tty:serve(Session, Reader),
        [_Setup, Farewell, Teardown] = collect_frames(),
        ?assert(contains(Farewell, ~"goodbye")),
        ?assertEqual(iolist_to_binary(io_ansi:cursor_show()), Teardown)
    end).

%% The farewell is painted over the frame the terminal shows, not an older one.
serve_repaints_latest_frame_of_stopped_view(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session0, view := ViewPid, reader := Reader} = Fixture) ->
        {cont, Session} = arizona_terminal_session:handle_key(Session0, ~"j"),
        [_Initial, _Counted] = collect_frames(),
        ViewPid ! {arizona_drain, 0},
        ok = await_down(Fixture),
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Farewell, _Teardown] = collect_frames(),
        ?assert(contains(Farewell, ~"count 1"))
    end).

%% The view's own cleanup failing is the view's error, logged by it: the session it was
%% serving is over either way.
serve_survives_raising_unmount(Config) when is_list(Config) ->
    with_farewell(#{raise_on_unmount => true}, fun(Fixture) ->
        #{session := Session, reader := Reader} = Fixture,
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        ok = await_down(Fixture)
    end).

%% serve/2 runs in the caller of start/3, which goes on after it: the linked reader's death
%% must not kill it, and nothing of the ended session may stay in its mailbox, where it
%% would act on the caller's next one.
serve_leaves_nothing_to_its_caller(Config) when is_list(Config) ->
    Self = self(),
    {Caller, Mon} = spawn_monitor(fun() ->
        _Prev = process_flag(trap_exit, true),
        {ok, Session} = arizona_terminal_session:start(
            arizona_term_farewell, #{}, arizona_term_demo_driver, [], fun(_Io) -> ok end
        ),
        Reader = spawn_link(fun() -> timer:sleep(infinity) end),
        ViewPid = arizona_terminal_session:pid(Session),
        self() ! {term_input, [4]},
        self() ! {term_input, ~"j"},
        ViewPid ! {arizona_view, ~"farewell", tick},
        %% Served after the tick, so its push is queued too.
        {ok, _Frame, _Observed} = arizona_live:render_current(ViewPid),
        ok = arizona_terminal_tty:serve(Session, Reader),
        true = process_flag(trap_exit, false),
        ?assertNot(is_process_alive(Reader)),
        Self ! {self(), process_info(self(), messages)}
    end),
    receive
        {Caller, Messages} -> ?assertEqual({messages, []}, Messages);
        {'DOWN', Mon, process, Caller, Reason} -> ct:fail({caller_died, Reason})
    after 5000 -> ct:fail(no_answer)
    end.

%% A process of the caller's own that ends normally says nothing about the session: the key
%% behind its 'EXIT' is still handled.
serve_ignores_normal_exit_of_other_process(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, reader := Reader}) ->
        _Initial = next_out(),
        self() ! {'EXIT', spawn(fun() -> ok end), normal},
        self() ! {term_input, ~"j"},
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Counted | _] = collect_frames(),
        ?assert(contains(Counted, ~"count 1"))
    end).

%% End of input is no quit path of the driver's, so the loop restores the terminal itself.
serve_restores_terminal_on_eof(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, reader := Reader}) ->
        _Initial = next_out(),
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        ?assertEqual([iolist_to_binary(io_ansi:cursor_show())], collect_frames())
    end).

%% A reload onto code whose mount/1 raises has no view to go on with: the error reaches the
%% caller, with the terminal restored and nothing left behind.
failed_reload_mount_restores_terminal(Config) when is_list(Config) ->
    with_reloader(fun() ->
        Gate = counters:new(1, []),
        ok = counters:put(Gate, 1, 1),
        with_farewell(#{mount_gate => Gate}, fun(#{session := Session, reader := Reader}) ->
            _Initial = next_out(),
            self() ! {arizona_reloader, reload},
            ?assertExit(
                {{{badmatch, false}, _Stack}, _Call}, arizona_terminal_tty:serve(Session, Reader)
            ),
            ?assertEqual([iolist_to_binary(io_ansi:cursor_show())], collect_frames()),
            ?assertEqual([], [Exit || {'EXIT', _From, _Reason} = Exit <- mailbox()])
        end)
    end).

%% A view stopped with a `normal` reason has ended all the same. The key and the eof behind
%% its 'EXIT' are not reached: they would paint once more.
serve_ends_on_normal_exit_of_view(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, view := ViewPid, reader := Reader} = Fixture) ->
        _Initial = next_out(),
        ok = arizona_live:stop(ViewPid),
        ok = await_down(Fixture),
        self() ! {term_input, ~"j"},
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        ?assertEqual([iolist_to_binary(io_ansi:cursor_show())], collect_frames())
    end).

%% With no reader there is no input left to serve, whatever its reason was.
serve_ends_on_exit_of_reader(Config) when is_list(Config) ->
    with_farewell(#{}, fun(#{session := Session, reader := Reader}) ->
        _Initial = next_out(),
        self() ! {'EXIT', Reader, normal},
        self() ! {term_input, ~"j"},
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        ?assertEqual([iolist_to_binary(io_ansi:cursor_show())], collect_frames())
    end).

%% A start that raises hands out no session to stop, so it cleans up after itself.
failed_start_leaves_nothing(Config) when is_list(Config) ->
    with_reloader(fun() ->
        Prev = process_flag(trap_exit, true),
        ?assertExit(
            {{{badmatch, false}, _Stack}, _Call},
            start_farewell(#{mount_gate => counters:new(1, [])}, fun(_Io) -> ok end)
        ),
        true = process_flag(trap_exit, Prev),
        ?assertEqual([], [Exit || {'EXIT', _From, _Reason} = Exit <- mailbox()]),
        ?assertNot(lists:member(self(), arizona_pubsub:subscribers(arizona_reloader))),
        ?assertEqual([], live_views(arizona_term_farewell))
    end).

%% The output function may end the session, as SSH's does for a stalled client. The view it
%% was painting for is stopped, not left running or killed without its unmount/1, also when
%% no session holds it yet.
failed_output_stops_view(Config) when is_list(Config) ->
    with_reloader(fun() ->
        Self = self(),
        Fail = fun(_Io) ->
            [ViewPid] = live_views(arizona_term_farewell),
            Self ! {painting, monitor(process, ViewPid)},
            exit(output_failed)
        end,
        ?assertExit(output_failed, start_farewell(#{}, Fail)),
        ?assertEqual(normal, painted_view_reason()),
        ?assertNot(lists:member(self(), arizona_pubsub:subscribers(arizona_reloader))),
        Paints = counters:new(1, []),
        {ok, Session} = start_farewell(#{}, fun(Io) ->
            ok = counters:add(Paints, 1, 1),
            case counters:get(Paints, 1) of
                1 -> ok;
                _Later -> Fail(Io)
            end
        end),
        ?assertExit(output_failed, arizona_terminal_session:handle_reload(Session)),
        ?assertEqual(normal, painted_view_reason()),
        ok = arizona_terminal_session:stop(Session)
    end).

%% The caller holds only the session it had before the reload, so a driver that stops on
%% the reload's paint leaves it no way to stop the fresh view.
quit_on_reload_stops_view(Config) when is_list(Config) ->
    with_reloader(fun() ->
        {ok, Session} = arizona_terminal_session:start(
            arizona_term_farewell, #{}, arizona_term_stop_driver, 1, fun(_Io) -> ok end
        ),
        ?assertEqual(quit, arizona_terminal_session:handle_reload(Session)),
        ?assertEqual([], live_views(arizona_term_farewell)),
        ok = arizona_terminal_session:stop(Session)
    end).

%% The output still works when the driver is what raised, so the terminal is restored
%% before the exception reaches the caller.
raising_driver_restores_terminal(Config) when is_list(Config) ->
    Session = start_raising([]),
    ?assertError(function_clause, arizona_terminal_session:handle_key(Session, ~"k")),
    ?assertEqual([~"raise-driver-teardown"], collect_frames()),
    ?assertError(function_clause, push_quit(Session)),
    ?assertEqual([~"raise-driver-teardown"], collect_frames()),
    ok = arizona_terminal_session:stop(Session).

%% What went wrong first is what explains the failure.
raising_teardown_keeps_the_first_exception(Config) when is_list(Config) ->
    Session = start_raising(bad_teardown),
    Raised = fun(Fun) ->
        try
            Fun()
        catch
            error:function_clause:Stacktrace ->
                [{arizona_term_raise_driver, Name, _Args, _Info} | _] = Stacktrace,
                Name
        end
    end,
    ?assertEqual(
        keys, Raised(fun() -> arizona_terminal_session:handle_key(Session, ~"k") end)
    ),
    ?assertEqual(paint, Raised(fun() -> push_quit(Session) end)),
    %% The driver restored nothing either time, so the session gave the cursor back.
    CursorShow = iolist_to_binary(io_ansi:cursor_show()),
    ?assertEqual([CursorShow, CursorShow], collect_frames()),
    ok = arizona_terminal_session:stop(Session).

bad_paint_restores_terminal(Config) when is_list(Config) ->
    Session = start_raising(bad_paint),
    ?assertError({case_clause, {_, carry_on, _}}, push_quit(Session)),
    ?assertEqual([~"raise-driver-teardown"], collect_frames()),
    ok = arizona_terminal_session:stop(Session).

bad_keys_restores_terminal(Config) when is_list(Config) ->
    Session = start_raising(bad_keys),
    ?assertError(
        {case_clause, {stop, bad_keys}}, arizona_terminal_session:handle_key(Session, ~"k")
    ),
    ?assertEqual([~"raise-driver-teardown"], collect_frames()),
    ok = arizona_terminal_session:stop(Session).

%% The setup goes out with the first frame, so there is nothing to undo.
bad_first_paint_writes_nothing(Config) when is_list(Config) ->
    ?assertError({case_clause, {_, carry_on, _}}, start_raising(bad_first_paint)),
    ?assertEqual([], collect_frames()).

%% The output function refused this frame alone, as `io:put_chars/1` does a byte that is
%% not UTF-8, so the teardown still goes through it.
refused_output_restores_terminal(Config) when is_list(Config) ->
    [ok = refused_output(Raise) || Raise <- [error, throw]],
    ok.

refused_output(Raise) ->
    Self = self(),
    {ok, Session} = start_farewell(#{}, fun(Io) ->
        case unicode:characters_to_binary(Io) of
            Bin when is_binary(Bin) ->
                Self ! {out, Bin},
                ok;
            _NotUtf8 ->
                erlang:Raise(badarg)
        end
    end),
    _Initial = next_out(),
    Effects = [arizona_term_demo_effects:log(<<"caf", 233:8>>)],
    Raised =
        try
            arizona_terminal_session:handle_push(Session, Effects)
        catch
            Class:badarg -> Class
        end,
    ?assertEqual(Raise, Raised),
    ?assertEqual([iolist_to_binary(io_ansi:cursor_show())], collect_frames()),
    ok = arizona_terminal_session:stop(Session).

%% One that exits can write no more: over SSH a second write would wait out the stalled
%% client again.
ended_output_is_not_written_again(Config) when is_list(Config) ->
    Writes = counters:new(1, []),
    {ok, Session} = start_farewell(#{}, fun(_Io) ->
        ok = counters:add(Writes, 1, 1),
        case counters:get(Writes, 1) of
            1 -> ok;
            _Later -> exit(client_stalled)
        end
    end),
    ?assertExit(client_stalled, arizona_terminal_session:handle_push(Session, [])),
    ?assertEqual(2, counters:get(Writes, 1)),
    ok = arizona_terminal_session:stop(Session).

%% A reload can land until the start has left the topic, so those are dropped after that.
%% The suspended pubsub holds the leave back until one has landed behind the view's end.
failed_start_leaves_no_reload(Config) when is_list(Config) ->
    with_reloader(fun() ->
        Self = self(),
        Fail = fun(_Io) ->
            ok = sys:suspend(arizona_pubsub),
            _ = spawn_link(fun() -> reload_during_leave(Self) end),
            exit(output_failed)
        end,
        try
            ?assertExit(output_failed, start_farewell(#{}, Fail))
        after
            %% Whatever failed, the next cases need it running.
            ok = sys:resume(arizona_pubsub)
        end,
        ?assertNot(lists:member(Self, arizona_pubsub:subscribers(arizona_reloader))),
        ?assertEqual([], [Reload || {arizona_reloader, reload} = Reload <- mailbox()])
    end).

%% --------------------------------------------------------------------
%% Read shape -- the reader forwards a codepoint list, not a byte binary.
%% --------------------------------------------------------------------

%% A local TTY in unicode mode delivers keys as a codepoint list; a non-Latin-1 key
%% ("€" is codepoint 8364) exceeds a byte, so iolist_to_binary would reject it with
%% badarg and take the loop (and its linked view) down. serve/2 must forward the list
%% intact to the session, which UTF-8 encodes it; the byte decoder then drops the
%% multibyte input, so the loop simply continues to the following eof.
serve_forwards_wide_codepoint_list(Config) when is_list(Config) ->
    #{session := Session, view := ViewPid, reader := Reader, vmon := VMon, rmon := RMon} =
        serve_fixture(),
    self() ! {term_input, [8364]},
    self() ! {term_input, eof},
    ok = arizona_terminal_tty:serve(Session, Reader),
    ?assert(down_within(VMon, ViewPid)),
    ?assert(down_within(RMon, Reader)).

%% --------------------------------------------------------------------
%% Dev reload -- the session remounts the view in place.
%% --------------------------------------------------------------------

%% A terminal client has no reconnect, so in dev mode a reload remounts the view on
%% fresh code inside the same session: the old view stops (its state resets, as a
%% browser page's does), the new one paints, and the loop keeps serving keys -- the
%% stopped view's 'EXIT' must not end it. A burst of broadcasts remounts once, so from
%% the first key's frame on the frames are exactly: that key, one remount, the next key
%% (a push the old view raced in before the first key is not part of the burst).
serve_remounts_on_reload(Config) when is_list(Config) ->
    with_reloader(fun() ->
        #{session := Session, view := ViewPid, reader := Reader, vmon := VMon} = capture_fixture(),
        ?assert(lists:member(self(), arizona_pubsub:subscribers(arizona_reloader))),
        _Initial = next_out(),
        self() ! {term_input, ~"j"},
        self() ! {arizona_reloader, reload},
        self() ! {arizona_reloader, reload},
        self() ! {arizona_reloader, reload},
        self() ! {term_input, ~"j"},
        self() ! {term_input, eof},
        ok = arizona_terminal_tty:serve(Session, Reader),
        [Moved, Remounted, MovedAgain, _Teardown] = from_frame(~"> Options", collect_frames()),
        ?assert(contains(Moved, ~"> Options")),
        ?assert(contains(Remounted, ~"> New Game")),
        ?assert(contains(MovedAgain, ~"> Options")),
        ?assert(down_within(VMon, ViewPid)),
        ?assertNot(lists:member(self(), arizona_pubsub:subscribers(arizona_reloader))),
        %% The view the reload mounted is reaped too, not only the one serve/2 was given.
        ?assertEqual([], live_views(arizona_term_demo))
    end).

%% Without the dev reloader (production) the session never joins the topic, and a
%% stray reload message changes nothing: the view keeps its state.
serve_ignores_reload_without_reloader(Config) when is_list(Config) ->
    undefined = application:get_env(arizona, reloader),
    #{session := Session, reader := Reader} = capture_fixture(),
    ?assertNot(lists:member(self(), arizona_pubsub:subscribers(arizona_reloader))),
    _Initial = next_out(),
    self() ! {term_input, ~"j"},
    self() ! {arizona_reloader, reload},
    self() ! {term_input, eof},
    ok = arizona_terminal_tty:serve(Session, Reader),
    [_Teardown, Last | _] = lists:reverse(collect_frames()),
    ?assert(contains(Last, ~"> Options")).

%% --------------------------------------------------------------------
%% Helpers
%% --------------------------------------------------------------------

%% Start a demo session (no-op Out) plus a blocking stand-in reader, both monitored, for
%% driving arizona_terminal_tty:serve/2 to an exit path.
serve_fixture() ->
    {ok, Session} = arizona_terminal_session:start(
        arizona_term_demo, #{}, arizona_term_demo_driver, [], fun(_Io) -> ok end
    ),
    ViewPid = arizona_terminal_session:pid(Session),
    Reader = spawn(fun() -> timer:sleep(infinity) end),
    #{
        session => Session,
        view => ViewPid,
        reader => Reader,
        vmon => monitor(process, ViewPid),
        rmon => monitor(process, Reader)
    }.

%% Run `Fun` with a session of the farewell view, trapping exits as the tty's run/3 does.
with_farewell(Bindings, Fun) ->
    Prev = process_flag(trap_exit, true),
    try
        Fun(capture_fixture(arizona_term_farewell, Bindings))
    after
        process_flag(trap_exit, Prev)
    end.

start_farewell(Bindings, Out) ->
    arizona_terminal_session:start(
        arizona_term_farewell, Bindings, arizona_term_demo_driver, [], Out
    ).

start_raising(Mode) ->
    Self = self(),
    {ok, Session} = arizona_terminal_session:start(
        arizona_term_farewell, #{}, arizona_term_raise_driver, Mode, fun(Io) ->
            Self ! {out, iolist_to_binary(Io)},
            ok
        end
    ),
    _Initial = next_out(),
    Session.

push_quit(Session) ->
    arizona_terminal_session:handle_push(Session, [arizona_term_demo_effects:quit()]).

%% The live processes running `Handler`, found by the label they give themselves.
live_views(Handler) ->
    [P || P <- processes(), proc_lib:get_label(P) =:= {arizona_live, Handler}].

%% Why the view a failing output was painting for ended.
painted_view_reason() ->
    receive
        {painting, Mon} ->
            receive
                {'DOWN', Mon, process, _ViewPid, Reason} -> Reason
            after 2000 -> still_running
            end
    after 0 -> not_painted
    end.

mailbox() ->
    {messages, Messages} = process_info(self(), messages),
    Messages.

%% The view's pushes and its 'EXIT' are all in the mailbox once its 'DOWN' is.
await_down(#{view := ViewPid, vmon := VMon}) ->
    true = down_within(VMon, ViewPid),
    ok.

%% The drain and the caller's request are both queued.
resume_once_called(ViewPid) ->
    case process_info(ViewPid, message_queue_len) of
        {message_queue_len, Len} when Len >= 2 -> sys:resume(ViewPid);
        {message_queue_len, _Len} -> resume_once_called(ViewPid)
    end.

%% A session whose Out sends each frame to the test process, plus a stand-in reader.
capture_fixture() ->
    capture_fixture(arizona_term_demo, #{}).

capture_fixture(Handler, Bindings) ->
    Self = self(),
    Out = fun(Io) ->
        Self ! {out, iolist_to_binary(Io)},
        ok
    end,
    {ok, Session} = arizona_terminal_session:start(
        Handler, Bindings, arizona_term_demo_driver, [], Out
    ),
    ViewPid = arizona_terminal_session:pid(Session),
    #{
        session => Session,
        view => ViewPid,
        reader => spawn(fun() -> timer:sleep(infinity) end),
        vmon => monitor(process, ViewPid)
    }.

%% The frames from the first one containing `Sub` on.
from_frame(Sub, Frames) ->
    lists:dropwhile(fun(Frame) -> not contains(Frame, Sub) end, Frames).

%% The dev reloader as `arizona_sup` reads it: enabled, with a rules list.
with_reloader(Fun) ->
    ok = application:set_env(arizona, reloader, #{enabled => true, rules => []}),
    try
        Fun()
    after
        ok = application:unset_env(arizona, reloader)
    end.

%% Wait for a monitored process to go DOWN.
down_within(Mon, Pid) ->
    receive
        {'DOWN', Mon, process, Pid, _Reason} -> true
    after 2000 -> false
    end.

%% The next frame the capturing Out wrote.
next_out() ->
    receive
        {out, Bin} -> Bin
    after 2000 ->
        ct:fail(no_output)
    end.

%% Every frame the capturing Out has written so far, in order.
collect_frames() ->
    receive
        {out, Bin} -> [Bin | collect_frames()]
    after 0 -> []
    end.

%% Sends `Pid` a reload once its leave is queued at the suspended pubsub.
reload_during_leave(Pid) ->
    {messages, Messages} = process_info(whereis(arizona_pubsub), messages),
    case [Call || {'$gen_call', {From, _Tag}, _Request} = Call <- Messages, From =:= Pid] of
        [] ->
            reload_during_leave(Pid);
        [_Leave] ->
            Pid ! {arizona_reloader, reload},
            sys:resume(arizona_pubsub)
    end.

contains(Frame, Sub) ->
    binary:match(Frame, Sub) =/= nomatch.
