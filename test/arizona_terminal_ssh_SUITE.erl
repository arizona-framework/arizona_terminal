-module(arizona_terminal_ssh_SUITE).
-include_lib("stdlib/include/assert.hrl").
-include_lib("common_test/include/ct.hrl").

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).
-export([serves_initial_frame/1]).
-export([key_moves_selection/1]).
-export([window_change_resizes/1]).
-export([restores_cursor_on_quit/1]).
-export([chat_broadcasts_to_all_terminals/1]).
-export([disconnect_removes_subscriber/1]).
-export([live_view_crash_tears_down/1]).
-export([stopping_view_says_goodbye/1]).
-export([bad_paint_ends_only_its_channel/1]).
-export([bad_push_paint_ends_only_its_channel/1]).
-export([bad_setup_ends_only_its_channel/1]).
-export([bad_teardown_ends_only_its_channel/1]).
-export([code_points_are_painted/1]).
-export([logged_error_holds_nothing_typed/1]).
-export([disconnected_view_says_goodbye/1]).
-export([stalled_clients_end_their_channels/1]).
-export([daemon_opts_bounds_sessions/1]).
-export([data_before_shell_keeps_channel/1]).
-export([window_change_before_shell_sizes_view/1]).
-export([second_shell_refused/1]).
-export([exec_replies_failure/1]).
-export([reload_remounts_in_place/1]).
%% The logger handler of `with_output_channels/2`.
-export([log/2]).

%% End-to-end: arizona_terminal_ssh serves the ?terminal demo view over a real SSH daemon,
%% driven by the OTP ssh client. A throwaway host key + accept-all password auth
%% make the daemon self-contained; the demo view is the same one the local TTY
%% runtime uses, proving the render target + live core are transport-agnostic.

-define(USER, "arizona").
-define(PASSWORD, "secret").

all() ->
    [
        serves_initial_frame,
        key_moves_selection,
        window_change_resizes,
        restores_cursor_on_quit,
        chat_broadcasts_to_all_terminals,
        disconnect_removes_subscriber,
        live_view_crash_tears_down,
        stopping_view_says_goodbye,
        bad_paint_ends_only_its_channel,
        bad_push_paint_ends_only_its_channel,
        bad_setup_ends_only_its_channel,
        bad_teardown_ends_only_its_channel,
        logged_error_holds_nothing_typed,
        code_points_are_painted,
        disconnected_view_says_goodbye,
        stalled_clients_end_their_channels,
        daemon_opts_bounds_sessions,
        data_before_shell_keeps_channel,
        window_change_before_shell_sizes_view,
        second_shell_refused,
        exec_replies_failure,
        reload_remounts_in_place
    ].

init_per_suite(Config) ->
    %% The demo view subscribes to a pubsub channel at mount, so the pg scope
    %% must be running (the arizona app is not started in this suite).
    PubSub = arizona_test_pubsub:start(),
    {ok, _Started} = application:ensure_all_started(ssh),
    SystemDir = filename:join(proplists:get_value(priv_dir, Config), "host_keys"),
    ok = filelib:ensure_path(SystemDir),
    ok = write_host_key(SystemDir),
    {ok, Daemon} = arizona_terminal_ssh:start(#{
        port => 0,
        handler => arizona_term_demo,
        driver => arizona_term_demo_driver,
        system_dir => SystemDir,
        daemon_opts => [
            {auth_methods, "password"},
            {user_passwords, [{?USER, ?PASSWORD}]}
        ]
    }),
    {ok, Info} = ssh:daemon_info(Daemon),
    Port = proplists:get_value(port, Info),
    [{daemon, Daemon}, {port, Port}, {pubsub, PubSub} | Config].

end_per_suite(Config) ->
    ok = ssh:stop_daemon(proplists:get_value(daemon, Config)),
    ok = arizona_test_pubsub:stop(proplists:get_value(pubsub, Config)),
    Config.

serves_initial_frame(Config) when is_list(Config) ->
    {Conn, _Ch} = connect(?config(port, Config)),
    Frame = recv_until(Conn, ~"== Arizona Terminal Demo ==", 3000),
    ?assert(contains(Frame, ~"> New Game")),
    ?assert(contains(Frame, ~"  Quit")),
    ?assert(contains(Frame, ~"[j/k] move")),
    %% The cursor is hidden for the duration of the session (no visible block).
    ?assert(contains(Frame, ~"\e[?25l")),
    ok = ssh:close(Conn).

restores_cursor_on_quit(Config) when is_list(Config) ->
    %% Quitting must restore the cursor hidden at session start, otherwise the
    %% client's terminal is left with an invisible cursor after the session ends.
    {Conn, Ch} = connect(?config(port, Config)),
    _ = recv_until(Conn, ~"== Arizona Terminal Demo ==", 3000),
    ok = ssh_connection:send(Conn, Ch, ~"q"),
    _ = recv_until(Conn, iolist_to_binary(io_ansi:cursor_show()), 3000),
    ok = ssh:close(Conn).

key_moves_selection(Config) when is_list(Config) ->
    {Conn, Ch} = connect(?config(port, Config)),
    _ = recv_until(Conn, ~"> New Game", 3000),
    ok = ssh_connection:send(Conn, Ch, ~"j"),
    Frame = recv_until(Conn, ~"> Options", 3000),
    ?assert(contains(Frame, ~"  New Game")),
    ok = ssh:close(Conn).

window_change_resizes(Config) when is_list(Config) ->
    {Conn, Ch} = connect(?config(port, Config)),
    %% The pty-req allocated 80x24; the view reflects it.
    _ = recv_until(Conn, ~"Terminal: 80x24", 3000),
    %% A window resize reaches the view's handle_info and updates the size.
    ok = ssh_connection:window_change(Conn, Ch, 100, 40),
    _ = recv_until(Conn, ~"Terminal: 100x40", 3000),
    ok = ssh:close(Conn).

chat_broadcasts_to_all_terminals(Config) when is_list(Config) ->
    %% A message typed in one terminal appears in every connected terminal's log.
    Port = ?config(port, Config),
    {ConnA, ChA} = connect(Port),
    {ConnB, _ChB} = connect(Port),
    _ = recv_until(ConnA, ~"== Arizona Terminal Demo ==", 3000),
    _ = recv_until(ConnB, ~"== Arizona Terminal Demo ==", 3000),
    %% A: navigate to "Send message" (index 2), open the input, type, send.
    ok = ssh_connection:send(ConnA, ChA, ~"j"),
    ok = ssh_connection:send(ConnA, ChA, ~"j"),
    ok = ssh_connection:send(ConnA, ChA, ~"\r"),
    %% The input line renders (exercises the conditional ?each over SSH).
    _ = recv_until(ConnA, ~"Message: ", 3000),
    %% One byte per send so each keystroke is its own key event.
    lists:foreach(fun(Char) -> ok = ssh_connection:send(ConnA, ChA, <<Char>>) end, "hello"),
    ok = ssh_connection:send(ConnA, ChA, ~"\r"),
    %% Both terminals' scrolling logs show the broadcast.
    _ = recv_until(ConnA, ~"hello", 3000),
    _ = recv_until(ConnB, ~"hello", 3000),
    ok = ssh:close(ConnA),
    ok = ssh:close(ConnB).

disconnect_removes_subscriber(Config) when is_list(Config) ->
    %% A connected terminal subscribes to demo; closing it must drop the
    %% subscription, otherwise the connected-client count never decreases. The
    %% live view is linked to its channel, but a normal channel stop doesn't kill
    %% it via the link -- the channel stops it explicitly in terminate/2.
    Port = ?config(port, Config),
    Before = length(arizona_pubsub:subscribers(demo)),
    {Conn, _Ch} = connect(Port),
    ok = wait_until(fun() -> length(arizona_pubsub:subscribers(demo)) =:= Before + 1 end),
    ok = ssh:close(Conn),
    ok = wait_until(fun() -> length(arizona_pubsub:subscribers(demo)) =:= Before end).

live_view_crash_tears_down(Config) when is_list(Config) ->
    %% An abnormal live-view crash must not leave the client with a frozen screen.
    %% ssh channels trap exits, so the linked live view's death arrives as an
    %% {'EXIT', _, _} message the channel must turn into a teardown + stop, rather
    %% than silently swallowing it (the pre-fix behaviour).
    Port = ?config(port, Config),
    Before = arizona_pubsub:subscribers(demo),
    {Conn, _Ch} = connect(Port),
    _ = recv_until(Conn, ~"== Arizona Terminal Demo ==", 3000),
    %% The live view backing this channel is the new demo subscriber.
    LivePid = wait_new_subscriber(Before),
    exit(LivePid, kill),
    %% The client receives the cursor-restore teardown (hidden at session start).
    _ = recv_until(Conn, iolist_to_binary(io_ansi:cursor_show()), 3000),
    ok = ssh:close(Conn).

stopping_view_says_goodbye(Config) when is_list(Config) ->
    %% A view that pushes effects and then stops may be gone before its channel handles
    %% them. The channel is suspended until it is, which forces that order: the client
    %% still gets the farewell, and then its terminal back.
    end_view(Config, fun(LivePid) ->
        LivePid ! {arizona_drain, 0},
        ok
    end).

disconnected_view_says_goodbye(Config) when is_list(Config) ->
    %% A view ended from the server, such as on a ban, ends its channel as a drain does.
    end_view(Config, fun(LivePid) ->
        arizona_live:disconnect(LivePid, [arizona_term_demo_effects:log(~"goodbye")])
    end).

end_view(Config, End) ->
    {Daemon, Port} = start_farewell_daemon(Config),
    {Conn, Ch} = connect(Port),
    _ = recv_until(Conn, ~"count 0", 3000),
    LivePid = new_farewell_view([]),
    {links, [Channel]} = process_info(LivePid, links),
    Mon = monitor(process, LivePid),
    ok = sys:suspend(Channel),
    ok = End(LivePid),
    receive
        {'DOWN', Mon, process, LivePid, _Reason} -> ok
    after 3000 -> ct:fail(view_still_running)
    end,
    ok = sys:resume(Channel),
    Output = recv_until(Conn, iolist_to_binary(io_ansi:cursor_show()), 3000),
    ?assert(contains(Output, ~"goodbye")),
    receive
        {ssh_cm, Conn, {closed, Ch}} -> ok
    after 3000 -> ct:fail(channel_still_open)
    end,
    ok = ssh:close(Conn),
    ok = ssh:stop_daemon(Daemon).

%% ssh converts what a channel writes in the process every channel of the connection shares,
%% so output it cannot convert has to be refused before it gets there.
bad_paint_ends_only_its_channel(Config) when is_list(Config) ->
    ok = lists:foreach(
        fun(Key) ->
            with_output_channels(Config, fun(Conn, Bad, View) ->
                ViewMon = monitor(process, View),
                ok = ssh_connection:send(Conn, Bad, Key),
                ?assertEqual(~"output-driver-teardown", recv_until_closed(Conn, Bad)),
                _ = await_logged(~"bad_output"),
                %% Stopped, so its unmount/1 ran, rather than killed by its link.
                ?assertEqual(normal, await_down(View, ViewMon))
            end)
        end,
        [~"j", ~"l"]
    ).

bad_push_paint_ends_only_its_channel(Config) when is_list(Config) ->
    with_output_channels(Config, fun(Conn, Bad, View) ->
        ViewMon = monitor(process, View),
        {links, [Channel]} = process_info(View, links),
        ok = ssh_connection:send(Conn, Bad, ~"p"),
        ok = wait_until(fun() -> channel_got_key(Channel) end),
        View ! {arizona_view, ~"farewell", tick},
        ?assertEqual(~"output-driver-teardown", recv_until_closed(Conn, Bad)),
        _ = await_logged(~"bad_output"),
        ?assertEqual(normal, await_down(View, ViewMon))
    end).

bad_setup_ends_only_its_channel(Config) when is_list(Config) ->
    with_output_channels(Config, fun(Conn, _Other, _View) ->
        ok = application:set_env(arizona_terminal, output_driver_setup, [junk]),
        try
            %% It goes out with the first frame, so the terminal was not touched.
            ?assertEqual(<<>>, recv_until_closed(Conn, open_shell(Conn))),
            _ = await_logged(~"bad_output")
        after
            ok = application:unset_env(arizona_terminal, output_driver_setup)
        end
    end).

%% The driver cannot restore the terminal, so the session gives it its cursor back.
bad_teardown_ends_only_its_channel(Config) when is_list(Config) ->
    ok = lists:foreach(
        fun(Key) ->
            with_output_channels(Config, fun(Conn, Bad, View) ->
                ViewMon = monitor(process, View),
                ok = ssh_connection:send(Conn, Bad, Key),
                ?assertEqual(
                    iolist_to_binary(io_ansi:cursor_show()), recv_until_closed(Conn, Bad)
                ),
                _ = await_logged(~"bad_output"),
                ?assertEqual(normal, await_down(View, ViewMon))
            end)
        end,
        [~"t", ~"b"]
    ).

%% The values of an error may hold what was typed, a password included.
logged_error_holds_nothing_typed(Config) when is_list(Config) ->
    ok = lists:foreach(
        fun({Keys, Error, Value}) ->
            with_output_channels(Config, fun(Conn, Bad, _View) ->
                ok = ssh_connection:send(Conn, Bad, Keys),
                _ = recv_until_closed(Conn, Bad),
                Text = await_logged(Error),
                ?assertNot(contains(Text, Value)),
                %% Where it was raised.
                ?assert(contains(Text, ~"arizona_terminal_session"))
            end)
        end,
        [
            {~"nhunter2", ~"bad argument", ~"hunter2"},
            {~"ihunter2", ~"bad_keys", ~"hunter2"},
            {~"j", ~"bad_output", ~"junk"}
        ]
    ).

%% A list with a code point no byte holds is no iodata, but ssh writes it as UTF-8.
code_points_are_painted(Config) when is_list(Config) ->
    with_output_channels(Config, fun(Conn, Ch, _View) ->
        ok = ssh_connection:send(Conn, Ch, ~"e"),
        ?assertEqual(~"P€", recv_channel(Conn, Ch)),
        ok = ssh_connection:send(Conn, Ch, ~"x"),
        ?assert(contains(recv_channel(Conn, Ch), ~"count 2"))
    end).

stalled_clients_end_their_channels(Config) when is_list(Config) ->
    %% A client that stops reading blocks its channel's writes. The channel gives up on it,
    %% and its view is stopped with it, rather than waiting for as long as the client stays
    %% connected. Three ways to stall, waited on together.
    SendTimeout = 6000,
    {Daemon, Port} = start_farewell_daemon(Config, [{send_timeout, SendTimeout}]),
    %% Nothing extends these clients' flow-control windows: one fills after some frames,
    %% the other on the first paint, before the channel has a session.
    Start = erlang:monotonic_time(millisecond),
    {Conn1, View1} = connect_window(Port, 60, []),
    _ = recv_until(Conn1, ~"count 0", 3000),
    {Conn2, View2} = connect_window(Port, 5, [View1]),
    %% This one has window to spare but stops reading its socket.
    {Conn3, View3} = connect_window(Port, 16#3FFFFFFF, [View1, View2]),
    _ = recv_until(Conn3, ~"count 0", 3000),
    ok = sys:suspend(Conn3),
    Stalled = [monitor_channel(View) || View <- [View1, View2, View3]],
    lists:foreach(
        fun(_N) -> View1 ! {arizona_view, ~"farewell", tick} end, lists:seq(1, 10)
    ),
    Line = binary:copy(~"x", 1024 * 1024),
    lists:foreach(
        fun(_N) -> View3 ! {arizona_view, ~"farewell", {log, Line}} end, lists:seq(1, 40)
    ),
    lists:foreach(
        fun({Channel, ChannelMon, {View, ViewMon}}) ->
            _ = await_down(Channel, ChannelMon),
            %% The daemon's own limit, longer than the default, is the one that applies.
            ?assert(erlang:monotonic_time(millisecond) - Start >= SendTimeout),
            %% Stopped, so its unmount/1 ran, rather than killed by its link.
            ?assertEqual(normal, await_down(View, ViewMon))
        end,
        Stalled
    ),
    ok = sys:resume(Conn3),
    ok = lists:foreach(fun ssh:close/1, [Conn1, Conn2, Conn3]),
    ok = ssh:stop_daemon(Daemon).

daemon_opts_bounds_sessions(Config) when is_list(Config) ->
    %% The daemon caps concurrent session channels by default, so a client cannot
    %% mount unlimited live views (each is a process + pubsub subscription).
    Base = #{port => 0, handler => my_handler, driver => my_driver, system_dir => "sysdir"},
    Opts = arizona_terminal_ssh:daemon_opts(Base),
    ?assert(is_integer(proplists:get_value(max_sessions, Opts))),
    ?assert(proplists:get_value(max_sessions, Opts) > 0),
    %% The framework shell + host key dir are wired into the daemon options.
    ?assertMatch({arizona_terminal_ssh, _}, proplists:get_value(ssh_cli, Opts)),
    ?assertEqual("sysdir", proplists:get_value(system_dir, Opts)),
    %% A caller's own max_sessions overrides the default -- exactly one entry (theirs).
    Opts2 = arizona_terminal_ssh:daemon_opts(Base#{daemon_opts => [{max_sessions, 3}]}),
    ?assertEqual([3], [N || {max_sessions, N} <- Opts2]),
    %% So do its own socket send limits.
    ?assertEqual([5000], [N || {send_timeout, N} <- Opts]),
    Opts3 = arizona_terminal_ssh:daemon_opts(Base#{daemon_opts => [{send_timeout, 9}]}),
    ?assertEqual([9], [N || {send_timeout, N} <- Opts3]).

data_before_shell_keeps_channel(Config) when is_list(Config) ->
    %% The pty-req -- not the shell request -- is what makes the ssh server spawn
    %% this channel process, so a keystroke can arrive while there is no session
    %% yet. Feeding it to the session crashed the channel (function_clause on an
    %% undefined session), killing it before the shell request that follows.
    {Conn, Ch} = connect_pty(?config(port, Config)),
    ok = ssh_connection:send(Conn, Ch, ~"j"),
    ok = ssh_connection:shell(Conn, Ch),
    Frame = recv_until(Conn, ~"== Arizona Terminal Demo ==", 3000),
    %% The premature keystroke was dropped, not applied: the menu is unmoved.
    ?assert(contains(Frame, ~"> New Game")),
    ok = ssh:close(Conn).

window_change_before_shell_sizes_view(Config) when is_list(Config) ->
    %% Same window: a resize before the shell request has no session to notify,
    %% but it is the geometry the view must mount with.
    {Conn, Ch} = connect_pty(?config(port, Config)),
    ok = ssh_connection:window_change(Conn, Ch, 100, 40),
    ok = ssh_connection:shell(Conn, Ch),
    _ = recv_until(Conn, ~"Terminal: 100x40", 3000),
    ok = ssh:close(Conn).

second_shell_refused(Config) when is_list(Config) ->
    %% A channel serves one view. Honoring a second shell request mounted another
    %% live view over the same channel -- two views painting the same terminal,
    %% with the first orphaned (terminate/2 only stops the one in state).
    Port = ?config(port, Config),
    Before = arizona_pubsub:subscribers(demo),
    {Conn, Ch} = connect(Port),
    _ = recv_until(Conn, ~"== Arizona Terminal Demo ==", 3000),
    ok = wait_until(fun() -> length(arizona_pubsub:subscribers(demo) -- Before) =:= 1 end),
    ok = ssh_connection:shell(Conn, Ch),
    %% The first tick is a second away -- ample time for a second mount to land.
    _ = recv_until(Conn, ~"Server ticks: 1", 3000),
    ?assertEqual(1, length(arizona_pubsub:subscribers(demo) -- Before)),
    ok = ssh:close(Conn).

exec_replies_failure(Config) when is_list(Config) ->
    %% This shell serves an interactive view only. Silently ignoring an exec
    %% request leaves a client that asked for a reply waiting for one that never
    %% comes; refusing it answers immediately.
    {Conn, Ch} = connect_pty(?config(port, Config)),
    ?assertEqual(failure, ssh_connection:exec(Conn, Ch, "ls", 3000)),
    ok = ssh:close(Conn).

%% In dev mode a reload remounts the channel's view on fresh code without closing
%% the channel -- an SSH client does not reconnect. The fresh view starts over (the
%% selection is back on the first item) but mounts with the channel's current
%% geometry, not the one the old view was first mounted with.
reload_remounts_in_place(Config) when is_list(Config) ->
    ok = application:set_env(arizona, reloader, #{enabled => true, rules => []}),
    try
        Before = arizona_pubsub:subscribers(demo),
        {Conn, Ch} = connect(?config(port, Config)),
        _ = recv_until(Conn, ~"> New Game", 3000),
        OldPid = wait_new_subscriber(Before),
        ok = ssh_connection:window_change(Conn, Ch, 100, 40),
        _ = recv_until(Conn, ~"Terminal: 100x40", 3000),
        ok = ssh_connection:send(Conn, Ch, ~"j"),
        _ = recv_until(Conn, ~"> Options", 3000),
        ok = arizona_reloader:broadcast(),
        Remounted = recv_until(Conn, ~"> New Game", 3000),
        ?assert(contains(Remounted, ~"Terminal: 100x40")),
        ok = wait_until(fun() -> not is_process_alive(OldPid) end),
        ?assertMatch([_], arizona_pubsub:subscribers(demo) -- Before),
        ok = ssh_connection:send(Conn, Ch, ~"j"),
        _ = recv_until(Conn, ~"> Options", 3000),
        ok = ssh:close(Conn)
    after
        ok = application:unset_env(arizona, reloader)
    end.

%% --------------------------------------------------------------------
%% Helpers
%% --------------------------------------------------------------------

%% Runs `Fun` with one of two channels a client has open on one connection, and the view
%% behind it. The other channel must still be served afterwards, on the same connection.
with_output_channels(Config, Fun) ->
    {Daemon, Port} = start_farewell_daemon(Config, arizona_term_output_driver, []),
    HandlerConfig = #{level => error, config => #{suite => self()}},
    ok = logger:add_handler(?MODULE, ?MODULE, HandlerConfig),
    try
        {ok, Conn} = ssh:connect("localhost", Port, connect_opts()),
        ConnMon = monitor(process, Conn),
        Ch1 = open_shell(Conn),
        ?assert(contains(recv_channel(Conn, Ch1), ~"count 0")),
        View1 = new_farewell_view([]),
        Ch2 = open_shell(Conn),
        ?assert(contains(recv_channel(Conn, Ch2), ~"count 0")),
        _Result = Fun(Conn, Ch2, new_farewell_view([View1])),
        ok = ssh_connection:send(Conn, Ch1, ~"x"),
        ?assert(contains(recv_channel(Conn, Ch1), ~"count 1")),
        receive
            {'DOWN', ConnMon, process, Conn, Reason} -> ct:fail({connection_ended, Reason})
        after 0 -> ok
        end,
        true = demonitor(ConnMon, [flush]),
        ok = ssh:close(Conn)
    after
        ok = logger:remove_handler(?MODULE),
        ok = ssh:stop_daemon(Daemon)
    end.

%% The error that ended a channel, as an operator finds it in the log.
await_logged(Error) ->
    receive
        {logged, Text} ->
            case contains(Text, Error) of
                true -> Text;
                false -> await_logged(Error)
            end
    after 3000 -> ct:fail({not_logged, Error})
    end.

%% The key is in the driver's state, so what follows it comes after.
channel_got_key(Channel) ->
    Text = io_lib:format("~p", [sys:get_state(Channel)]),
    contains(unicode:characters_to_binary(Text), ~"junk").

-spec log(logger:log_event(), logger:handler_config()) -> ok.
log(Event, #{config := #{suite := Suite}}) ->
    Suite ! {logged, unicode:characters_to_binary(logger_formatter:format(Event, #{}))},
    ok.

open_shell(Conn) ->
    {ok, Ch} = ssh_connection:session_channel(Conn, 5000),
    ok = ssh_connection:shell(Conn, Ch),
    Ch.

%% The next data of one channel.
recv_channel(Conn, Ch) ->
    receive
        {ssh_cm, Conn, {data, Ch, 0, Bin}} -> Bin
    after 3000 -> ct:fail({nothing_received, Ch})
    end.

%% All the data one channel still sends, up to its close.
recv_until_closed(Conn, Ch) ->
    receive
        {ssh_cm, Conn, {data, Ch, 0, Bin}} ->
            <<Bin/binary, (recv_until_closed(Conn, Ch))/binary>>;
        {ssh_cm, Conn, {closed, Ch}} ->
            <<>>
    after 3000 -> ct:fail({not_closed, Ch})
    end.

%% The farewell view that is not one of `Known`, found by the label it gives itself.
new_farewell_view(Known) ->
    Views = fun() ->
        [P || P <- processes(), proc_lib:get_label(P) =:= {arizona_live, arizona_term_farewell}]
    end,
    ok = wait_until(fun() -> length(Views() -- Known) =:= 1 end),
    [Pid] = Views() -- Known,
    Pid.

connect_window(Port, Window, Known) ->
    {ok, Conn} = ssh:connect("localhost", Port, connect_opts()),
    {ok, Ch} = ssh_connection:session_channel(Conn, Window, min(Window, 32768), 5000),
    ok = ssh_connection:shell(Conn, Ch),
    {Conn, new_farewell_view(Known)}.

monitor_channel(View) ->
    {links, [Channel]} = process_info(View, links),
    {Channel, monitor(process, Channel), {View, monitor(process, View)}}.

await_down(Pid, Mon) ->
    receive
        {'DOWN', Mon, process, Pid, Reason} -> Reason
    after 15000 -> ct:fail({still_running, Pid})
    end.

%% Wait until exactly one subscriber has been added to the demo channel since
%% `Before`, returning its pid (the live view the just-connected channel mounted).
wait_new_subscriber(Before) ->
    wait_new_subscriber(Before, erlang:monotonic_time(millisecond) + 3000).

wait_new_subscriber(Before, Deadline) ->
    case arizona_pubsub:subscribers(demo) -- Before of
        [Pid] ->
            Pid;
        _ ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true ->
                    timer:sleep(50),
                    wait_new_subscriber(Before, Deadline);
                false ->
                    ct:fail(no_new_subscriber)
            end
    end.

%% Poll Pred until it returns true or a 3s deadline passes.
wait_until(Pred) ->
    wait_until(Pred, erlang:monotonic_time(millisecond) + 3000).

wait_until(Pred, Deadline) ->
    case Pred() of
        true ->
            ok;
        false ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true ->
                    timer:sleep(50),
                    wait_until(Pred, Deadline);
                false ->
                    ct:fail(wait_until_timeout)
            end
    end.

%% A throwaway RSA host key so the daemon has a system_dir key without shelling
%% out to ssh-keygen.
write_host_key(Dir) ->
    Key = public_key:generate_key({rsa, 2048, 65537}),
    Pem = public_key:pem_encode([public_key:pem_entry_encode('RSAPrivateKey', Key)]),
    file:write_file(filename:join(Dir, "ssh_host_rsa_key"), Pem).

%% Connect as the OTP ssh client, allocate an 80x24 pty, and request a shell --
%% the same sequence `ssh -t` performs.
start_farewell_daemon(Config) ->
    start_farewell_daemon(Config, []).

start_farewell_daemon(Config, DaemonOpts) ->
    start_farewell_daemon(Config, arizona_term_demo_driver, DaemonOpts).

start_farewell_daemon(Config, Driver, DaemonOpts) ->
    {ok, Daemon} = arizona_terminal_ssh:start(#{
        port => 0,
        handler => arizona_term_farewell,
        driver => Driver,
        system_dir => filename:join(?config(priv_dir, Config), "host_keys"),
        daemon_opts => [
            {auth_methods, "password"},
            {user_passwords, [{?USER, ?PASSWORD}]}
            | DaemonOpts
        ]
    }),
    {ok, Info} = ssh:daemon_info(Daemon),
    {Daemon, proplists:get_value(port, Info)}.

connect_opts() ->
    [
        {user, ?USER},
        {password, ?PASSWORD},
        {silently_accept_hosts, true},
        {user_interaction, false}
    ].

connect(Port) ->
    {Conn, Ch} = connect_pty(Port),
    ok = ssh_connection:shell(Conn, Ch),
    {Conn, Ch}.

%% The same sequence stopped one step short of the shell request. The pty-req is
%% already enough for the ssh server to spawn the channel process, so this is the
%% window in which a client's data / window-change reaches a channel that has no
%% session yet.
connect_pty(Port) ->
    {ok, Conn} = ssh:connect("localhost", Port, connect_opts()),
    {ok, Ch} = ssh_connection:session_channel(Conn, 5000),
    success = ssh_connection:ptty_alloc(Conn, Ch, [
        {term, "xterm"}, {width, 80}, {height, 24}
    ]),
    {Conn, Ch}.

%% Accumulate channel data until `Pattern` appears or the deadline passes. The
%% demo ticks every second, so frames keep arriving -- match on content, not idle.
recv_until(Conn, Pattern, Timeout) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    recv_until(Conn, Pattern, Deadline, <<>>).

recv_until(Conn, Pattern, Deadline, Acc) ->
    case binary:match(Acc, Pattern) of
        nomatch ->
            Remaining = Deadline - erlang:monotonic_time(millisecond),
            case Remaining =< 0 of
                true ->
                    ct:fail({not_received, Pattern, Acc});
                false ->
                    receive
                        {ssh_cm, Conn, {data, _Ch, 0, Bin}} ->
                            recv_until(Conn, Pattern, Deadline, <<Acc/binary, Bin/binary>>);
                        {ssh_cm, Conn, _Other} ->
                            recv_until(Conn, Pattern, Deadline, Acc)
                    after Remaining ->
                        ct:fail({not_received, Pattern, Acc})
                    end
            end;
        _Found ->
            Acc
    end.

contains(Frame, Sub) ->
    binary:match(Frame, Sub) =/= nomatch.
