-module(arizona_terminal_template_SUITE).
-moduledoc false.
-include_lib("stdlib/include/assert.hrl").
-include_lib("common_test/include/ct.hrl").

%% How the parse transform compiles `?terminal`: the backend's markers, escaping,
%% styles and the vocabulary it rejects at compile time. Each source names the
%% backend the way arizona_terminal.hrl's macro does.

-export([all/0]).
-export([groups/0]).
-export([terminal_target_marked/1]).
-export([error_template_answers_the_crash_text/1]).
-export([terminal_value_marked_for_escape/1]).
-export([terminal_sanitizes_control_chars/1]).
-export([terminal_renders_styled_ansi/1]).
-export([terminal_custom_sgr_attr/1]).
-export([terminal_fg_attr/1]).
-export([terminal_unknown_style_rejected/1]).
-export([terminal_unknown_false_style_rejected/1]).
-export([terminal_unknown_attr_rejected/1]).
-export([terminal_unknown_tag_rejected/1]).
-export([terminal_known_tags_accepted/1]).
-export([terminal_event_command_rejected/1]).
-export([terminal_dynamic_attr_rejected/1]).
-export([terminal_each_renders/1]).
-export([terminal_builder_of_other_target_rejected/1]).
-export([terminal_builder_rejected_outside_terminal/1]).
-export([errors_are_worded_at_compile_time/1]).
-export([errors_are_worded_by_the_compiler/1]).
-export([stream_of_many_elements_is_worded/1]).
-export([stateful_in_layout_is_worded/1]).
-export([error_advice_works/1]).

all() ->
    [{group, terminal}, {group, errors}].

groups() ->
    [
        {terminal, [parallel], [
            terminal_target_marked,
            error_template_answers_the_crash_text,
            terminal_value_marked_for_escape,
            terminal_sanitizes_control_chars,
            terminal_renders_styled_ansi,
            terminal_custom_sgr_attr,
            terminal_fg_attr,
            terminal_unknown_style_rejected,
            terminal_unknown_false_style_rejected,
            terminal_unknown_attr_rejected,
            terminal_unknown_tag_rejected,
            terminal_known_tags_accepted,
            terminal_event_command_rejected,
            terminal_dynamic_attr_rejected,
            terminal_each_renders,
            terminal_builder_of_other_target_rejected,
            terminal_builder_rejected_outside_terminal
        ]},
        %% The reasons the core leaves to the target to word, raised for real.
        {errors, [parallel], [
            errors_are_worded_at_compile_time,
            errors_are_worded_by_the_compiler,
            stream_of_many_elements_is_worded,
            stateful_in_layout_is_worded,
            error_advice_works
        ]}
    ].

terminal_target_marked(Config) when is_list(Config) ->
    %% A ?terminal template carries `backend => arizona_terminal`.
    Mod = compile_module(
        "-module(pt_term_marked). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {line, [green], [arizona_template:get(msg, Bindings)]}"
        "    ). "
    ),
    T = Mod:render(#{msg => ~"hi"}),
    ?assertEqual(arizona_terminal, maps:get(backend, T)).

%% A `?terminal` value interpolation is now escape-marked (`{esc, Fun}`), like
%% the HTML backend, so the terminal escaper (control-char sanitizer) runs on it
%% at the render boundary. Before, terminal values were emitted bare.
terminal_value_marked_for_escape(Config) when is_list(Config) ->
    Mod = compile_module(
        "-module(pt_term_esc). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {col, [], [{line, [], [arizona_template:get(msg, Bindings)]}]}"
        "    ). "
    ),
    T = Mod:render(#{msg => ~"hi"}),
    ?assertMatch([{_Az, {esc, _Fun}, {pt_term_esc, 1}}], maps:get(d, T)),
    [{_, {esc, Fun}, _}] = maps:get(d, T),
    ?assertEqual(~"hi", Fun()).

%% A `?terminal` dynamic value carrying control bytes is sanitized at render, so
%% it cannot inject ANSI/OSC escape sequences into the terminal (the terminal
%% analog of XSS). ESC and BEL from the value are stripped -- neutralizing the
%% OSC-52 clipboard write -- while printable bytes and UTF-8 survive. The line's
%% own ANSI (CSI `\e[`) is framework static, not a dynamic value, so it is intact.
terminal_sanitizes_control_chars(Config) when is_list(Config) ->
    Mod = compile_module(
        "-module(pt_term_sanitize). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {col, [], [{line, [], [arizona_template:get(msg, Bindings)]}]}"
        "    ). "
    ),
    %% 'a' ESC ]52;c;<base64> BEL 'b' -- an OSC-52 clipboard-write injection.
    %% (Erlang has no `\a` escape, so BEL 0x07 is written as an explicit byte.)
    {Output, _Snap} = arizona_render:render(Mod:render(#{msg => <<"a\e]52;c;ZXZpbA==", 7, "b">>})),
    Bin = iolist_to_binary(Output),
    ?assertEqual(nomatch, binary:match(Bin, ~"\e]")),
    ?assertEqual(nomatch, binary:match(Bin, <<7>>)),
    ?assertNotEqual(nomatch, binary:match(Bin, ~"]52;c;ZXZpbA==")),
    %% UTF-8 multi-byte content is preserved byte-intact.
    {Output2, _} = arizona_render:render(Mod:render(#{msg => <<"café"/utf8>>})),
    ?assertNotEqual(nomatch, binary:match(iolist_to_binary(Output2), <<"café"/utf8>>)).

terminal_renders_styled_ansi(Config) when is_list(Config) ->
    Mod = compile_module(
        "-module(pt_term_styled). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {col, [], ["
        "            {line, [green], [arizona_template:get(msg, Bindings)]}"
        "        ]}"
        "    ). "
    ),
    T = Mod:render(#{msg => ~"hi"}),
    {Output, _Snap} = arizona_render:render(T),
    %% green SGR (\e[32m), the dynamic text, then the line's reset+newline
    %% (\e[0m\n) followed by the col's reset (\e[0m).
    ?assertEqual(~"\e[32mhi\e[0m\n\e[0m", iolist_to_binary(Output)).

terminal_custom_sgr_attr(Config) when is_list(Config) ->
    %% {sgr, Escape} emits a raw escape verbatim (escape hatch for custom codes).
    Mod = compile_module(
        "-module(pt_term_sgr). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{sgr, <<\"\\e[1m\">>}], [arizona_template:get(msg, Bindings)]}"
        "    ). "
    ),
    T = Mod:render(#{msg => ~"x"}),
    {Output, _Snap} = arizona_render:render(T),
    ?assertEqual(~"\e[1mx\e[0m", iolist_to_binary(Output)).

terminal_fg_attr(Config) when is_list(Config) ->
    %% {fg, Index} selects a 256-colour palette entry.
    Mod = compile_module(
        "-module(pt_term_fg). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{fg, <<\"208\">>}], [arizona_template:get(msg, Bindings)]}"
        "    ). "
    ),
    T = Mod:render(#{msg => ~"x"}),
    {Output, _Snap} = arizona_render:render(T),
    ?assertEqual(~"\e[38;5;208mx\e[0m", iolist_to_binary(Output)).

terminal_unknown_style_rejected(Config) when is_list(Config) ->
    assert_parse_error(
        "-module(pt_term_bad_style). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [grween], [arizona_template:get(x, Bindings)]}"
        "    ). ",
        fun
            ({render_reject, _}) -> true;
            (_) -> false
        end
    ).

%% A static `false` emits nothing, but a misspelled style is still a typo: it is
%% rejected like the `true` form, not dropped silently.
terminal_unknown_false_style_rejected(Config) when is_list(Config) ->
    assert_parse_error(
        "-module(pt_term_bad_false_style). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{bolld, false}], [arizona_template:get(x, Bindings)]}"
        "    ). ",
        fun
            ({render_reject, _}) -> true;
            (_) -> false
        end
    ).

terminal_unknown_attr_rejected(Config) when is_list(Config) ->
    assert_parse_error(
        "-module(pt_term_bad_attr). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{class, <<\"box\">>}], [arizona_template:get(x, Bindings)]}"
        "    ). ",
        fun
            ({render_reject, _}) -> true;
            (_) -> false
        end
    ).

%% The terminal backend rejects an unknown attribute name loudly but used to accept
%% ANY tag as a transparent container, so a typo'd tag silently lost its meaning:
%% `{'BR', [], []}` emitted a style reset instead of a newline, and `{'Line', ...}`
%% dropped the newline the author asked for. The vocabulary is closed -- reject an
%% unknown element the same way an unknown attribute is rejected.
terminal_unknown_tag_rejected(Config) when is_list(Config) ->
    Bad = [
        {"pt_term_bad_tag", "{'div', [], [arizona_template:get(x, Bindings)]}"},
        %% The exact silent-typo shapes: a terminal tag in the wrong case.
        {"pt_term_upper_br", "{'BR', [], []}"},
        {"pt_term_upper_line", "{'Line', [], [arizona_template:get(x, Bindings)]}"}
    ],
    lists:foreach(
        fun({Mod, Elem}) ->
            assert_parse_error(
                lists:flatten([
                    "-module(",
                    Mod,
                    "). ",
                    "-export([render/1]). render(Bindings) -> ",
                    "arizona_template:target(arizona_terminal, {col, [], [",
                    Elem,
                    "]}). "
                ]),
                fun
                    ({render_reject, _}) -> true;
                    (_) -> false
                end
            )
        end,
        Bad
    ).

%% Control: every documented tag still compiles and keeps its emission -- `line`
%% resets and breaks, `br` breaks, the rest are transparent containers.
terminal_known_tags_accepted(Config) when is_list(Config) ->
    Mod = compile_module(
        "-module(pt_term_tags_ok). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, {col, [], ["
        "        {row, [], [{text, [], [<<\"a\">>]}, {span, [], [<<\"b\">>]}]}, "
        "        {line, [], [<<\"c\">>]}, "
        "        {br, [], []}"
        "    ]}). "
    ),
    {Output, _Snap} = arizona_render:render(Mod:render(#{})),
    ?assertEqual(~"a\e[0mb\e[0m\e[0mc\e[0m\n\n\e[0m", iolist_to_binary(Output)).

terminal_event_command_rejected(Config) when is_list(Config) ->
    assert_parse_error(
        "-module(pt_term_bad_cmd). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{az_click, arizona_terminal_effect:bell()}], "
        "               [arizona_template:get(x, Bindings)]}"
        "    ). ",
        fun
            ({render_reject, _}) -> true;
            (_) -> false
        end
    ).

terminal_dynamic_attr_rejected(Config) when is_list(Config) ->
    assert_parse_error(
        "-module(pt_term_dyn_attr). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, "
        "        {text, [{fg, arizona_template:get(color, Bindings)}], "
        "               [arizona_template:get(x, Bindings)]}"
        "    ). ",
        fun
            ({render_reject, _}) -> true;
            (_) -> false
        end
    ).

terminal_each_renders(Config) when is_list(Config) ->
    %% ?each inside ?terminal compiles each item with the terminal backend and
    %% renders one ANSI line per list element.
    Mod = compile_module(
        "-module(pt_term_each). "
        "-export([render/1]). "
        "render(Bindings) -> "
        "    arizona_template:target(arizona_terminal, {col, [], ["
        "        arizona_template:each("
        "            fun(Item) -> {line, [], [Item]} end,"
        "            arizona_template:get(items, Bindings))"
        "    ]}). "
    ),
    T = Mod:render(#{items => [~"a", ~"b"]}),
    {Output, _Snap} = arizona_render:render(T),
    Bin = iolist_to_binary(Output),
    ?assertNotEqual(nomatch, binary:match(Bin, ~"a\e[0m\n")),
    ?assertNotEqual(nomatch, binary:match(Bin, ~"b\e[0m\n")).

%% A command of another target's builder is named before the attribute holding it: no
%% terminal driver runs a browser's command, wherever it is written.
terminal_builder_of_other_target_rejected(Config) when is_list(Config) ->
    ?assertEqual(
        {arizona_parse_transform, {target, {builder_target, arizona_js, html, terminal}}},
        compile_error(
            "pt_term_js_cmd", terminal("{text, [{az_click, arizona_js:reload()}], [~\"x\"]}")
        )
    ).

%% The reverse: a browser runs no terminal command.
terminal_builder_rejected_outside_terminal(Config) when is_list(Config) ->
    ?assertEqual(
        {arizona_parse_transform,
            {target, {builder_target, arizona_terminal_effect, terminal, html}}},
        compile_error(
            "pt_term_bell_html",
            "arizona_template:target(arizona_html, "
            "{button, [{az_click, arizona_terminal_effect:bell()}], [~\"x\"]})"
        )
    ).

%% Each is reported under this backend, whose words name the terminal's own elements.
errors_are_worded_at_compile_time(Config) when is_list(Config) ->
    Each = fun(Callback) ->
        "{col, [], [arizona_template:each(" ++ Callback ++
            ", arizona_template:get(xs, Bindings))]}"
    end,
    Cases = [
        {computed_element_tag, "{col, [], [{arizona_template:get(tag, Bindings), [], []}]}",
            ~"{line, [bold]"},
        {element_in_comprehension,
            "{col, [], [[{line, [], [X]} || X <- arizona_template:get(xs, Bindings)]]}",
            ~"{line, [], [X]}"},
        {each_body_not_element, Each("fun(X) -> X end"), ~"as a line"},
        {each_stream_body_not_element, Each("fun(X, _K) -> X end"), ~"{line, [], [Item]}"},
        {each_stream_body_control_flow,
            Each("fun(X, _K) -> case X of a -> {line, [], []}; _ -> {text, [], []} end end"),
            ~"{col, [], [case Item"},
        {each_named_fun_multi_clause, Each("fun row/1"), ~"{line, [], [case X"},
        {each_named_fun_undefined, Each("fun missing/1"), ~"{line, [], [X]}"},
        {each_remote_fun_ref, Each("fun other_mod:row/1"), ~"{line, [], [X]}"},
        {improper_template_list, "{col, [], [~\"a\" | arizona_template:get(xs, Bindings)]}",
            ~"{line, [], [~\"first\"]}"},
        {local_unsupported, "{line, [], [arizona_template:local(k, ~\"x\")]}",
            ~"terminal keeps none"},
        {local_orphaned, "[{line, [], []}, arizona_template:local(k, ~\"x\")]",
            ~"terminal keeps none"},
        {nodiff_value, "{line, [{az_nodiff, true}], []}", ~"first frame"},
        {nested_nodiff, "{col, [], [{line, [az_nodiff], []}]}", ~"first frame"},
        {effect_in_content, "{line, [], [arizona_terminal_effect:bell()]}", ~"terminal driver"},
        {effect_in_content, "{line, [], [arizona_effect:push_event(~\"x\")]}", ~"terminal driver"}
    ],
    ok = lists:foreach(
        fun({Reason, Body, Words}) ->
            {Formatter, Raised} = compile_error("pt_term_worded", terminal(Body)),
            ?assertEqual({arizona_terminal, Reason}, {Formatter, Raised}),
            assert_worded(Formatter:format_error(Raised), Words)
        end,
        Cases
    ).

%% The same through the compiler and the package's header, as an app meets it.
errors_are_worded_by_the_compiler(Config) when is_list(Config) ->
    File = filename:join(?config(priv_dir, Config), "pt_term_file.erl"),
    ok = file:write_file(
        File,
        ~"""
    -module(pt_term_file).
    -include_lib("arizona/include/arizona_stateless.hrl").
    -include("arizona_terminal.hrl").
    -export([render/1]).
    render(Bindings) ->
        ?terminal(
            {line, [], [?local(k, ?get(x))]}
        ).
    """
    ),
    Include = filename:join(code:lib_dir(arizona_terminal), "include"),
    {error, [{File, [{Location, Formatter, Reason}]}], []} =
        compile:file(File, [return_errors, binary, {i, Include}]),
    ?assertEqual(7, erl_anno:line(Location)),
    ?assertEqual({arizona_terminal, local_unsupported}, {Formatter, Reason}),
    assert_worded(Formatter:format_error(Reason), ~"terminal keeps none").

%% Raised as the frame renders: only then is the source known to be a stream.
stream_of_many_elements_is_worded(Config) when is_list(Config) ->
    Mod = compile_module(
        source(
            "pt_term_many",
            terminal(
                "{col, [], [arizona_template:each("
                "fun(X, _K) -> [{line, [], [X]}, {line, [], [X]}] end, "
                "arizona_template:get(xs, Bindings))]}"
            )
        )
    ),
    Stream = arizona_stream:new(fun(X) -> X end, [~"a"]),
    {Reason, Message} = raised(fun() -> render_text(Mod, #{xs => Stream}) end),
    ?assertMatch({arizona_loc, {pt_term_many, _}, stream_each_multi_root}, Reason),
    assert_worded(Message, ~"one element per item"),
    %% A map, which has no keyed op, takes the same callback, its key first.
    ?assertEqual(~"k\e[0m\nk\e[0m\n\e[0m", render_text(Mod, #{xs => #{k => ~"a"}})).

%% A `?terminal` view served over HTTP or written to a file may have layouts.
stateful_in_layout_is_worded(Config) when is_list(Config) ->
    Layout = compile_module(
        source(
            "pt_term_layout",
            terminal(
                "{col, [], [arizona_template:stateful(arizona_term_farewell, #{}), "
                "az:inner_content(Bindings)]}"
            )
        )
    ),
    {Reason, Message} = raised(fun() ->
        arizona_render:render_view_to_iolist(arizona_term_farewell, #{
            layouts => [{Layout, render}]
        })
    end),
    {arizona_loc, {Layout, _}, Inner} = Reason,
    ?assertEqual({stateful_in_layout, Layout, render, arizona_term_farewell}, Inner),
    assert_worded(Message, ~"never repaint"),
    ?assert(contains(Message, ~"pt_term_layout:render/1")),
    ?assert(contains(Message, ~"arizona_term_farewell")).

%% What the messages tell the author to write does compile and print.
error_advice_works(Config) when is_list(Config) ->
    Rows = fun(Callback) ->
        "arizona_template:each(" ++ Callback ++ ", arizona_template:get(xs, Bindings))"
    end,
    Stream = arizona_stream:new(fun(X) -> X end, [a, ~"b"]),
    Cases = [
        {
            "case arizona_template:get(x, Bindings) of "
            "a -> {line, [bold], [~\"A\"]}; _ -> {line, [], [~\"b\"]} end",
            #{x => a},
            ~"\e[1mA\e[0m\n"
        },
        {
            Rows(
                "fun(X, _K) -> {col, [], [case X of a -> {line, [bold], [~\"A\"]}; "
                "_ -> {line, [], [X]} end]} end"
            ),
            #{xs => Stream},
            ~"\e[1mA\e[0m\n\e[0mb\e[0m\n\e[0m"
        },
        {
            Rows("fun(X, _K) -> {col, [], [{line, [], [X]}, {line, [], [~\"--\"]}]} end"),
            #{xs => Stream},
            ~"a\e[0m\n--\e[0m\n\e[0mb\e[0m\n--\e[0m\n\e[0m"
        },
        {
            Rows("fun(Key, Value) -> {line, [], [Key, ~\": \", Value]} end"),
            #{xs => #{k => ~"v"}},
            ~"k: v\e[0m\n"
        },
        {
            "{line, [], [~\"first\"]}, " ++ Rows("fun(X) -> {line, [], [X]} end"),
            #{xs => [~"b"]},
            ~"first\e[0m\nb\e[0m\n"
        }
    ],
    ok = lists:foreach(
        fun({Children, Bindings, Expected}) ->
            Mod = compile_module(
                source("pt_term_advice", terminal("{col, [], [" ++ Children ++ "]}"))
            ),
            ?assertEqual(<<Expected/binary, "\e[0m">>, render_text(Mod, Bindings))
        end,
        Cases
    ),
    Nodiff = compile_module(
        source(
            "pt_term_nodiff", terminal("{line, [az_nodiff], [arizona_template:get(x, Bindings)]}")
        )
    ),
    ?assertEqual(~"x\e[0m\n", render_text(Nodiff, #{x => ~"x"})).

%% --------------------------------------------------------------------
%% Helpers
%% --------------------------------------------------------------------

terminal(Body) ->
    "arizona_template:target(arizona_terminal, " ++ Body ++ ")".

source(Mod, Body) ->
    "-module(" ++ Mod ++ "). -export([render/1]). render(Bindings) -> _ = Bindings, " ++ Body ++
        ". ".

%% Holds `Words`, and nothing of another target's vocabulary.
assert_worded(Message, Words) ->
    Bin = unicode:characters_to_binary(Message),
    ?assert(contains(Bin, Words), Bin),
    [
        ?assertNot(contains(Bin, Foreign), Bin)
     || Foreign <- [~"az_key", ~"az_click", ~"az-", ~"{li,", ~"on_tap", ~"HTML", ~"browser"],
        %% The one directive a terminal template shares with the others.
        Foreign =/= ~"az-" orelse not contains(Bin, ~"az-nodiff")
    ],
    ok.

contains(Bin, Sub) ->
    binary:match(Bin, Sub) =/= nomatch.

render_text(Mod, Bindings) ->
    iolist_to_binary(arizona_render:render_to_iolist(Mod:render(Bindings))).

%% What `Fun` raises, with the message a shell prints for it.
raised(Fun) ->
    try Fun() of
        Result -> ct:fail({expected_error, Result})
    catch
        error:Reason:Stacktrace ->
            Message = erl_error:format_exception(error, Reason, Stacktrace),
            {Reason, unicode:characters_to_binary(Message)}
    end.

%% The module the compiler asks to word the error, and the reason it hands it. The second
%% form is a callback some cases name.
compile_error(Mod, Body) ->
    Source = source(Mod, Body) ++ "row(a) -> {line, [], []}; row(X) -> {line, [], [X]}. ",
    {error, [{_File, [{_Line, Formatter, Reason}]}], []} =
        arizona_parse_transform:parse_transform(parse_forms(Source), []),
    {Formatter, Reason}.

parse_forms(Source) ->
    {ok, Tokens, _} = erl_scan:string(Source),
    [
        begin
            {ok, F} = erl_parse:parse_form(Toks),
            F
        end
     || Toks <- split_forms(Tokens)
    ].

compile_module(Source) ->
    TransformedForms = arizona_parse_transform:parse_transform(parse_forms(Source), []),
    {ok, Mod, Bin} = compile:forms(TransformedForms, [return_errors]),
    {module, Mod} = code:load_binary(Mod, "", Bin),
    Mod.

assert_parse_error(Source, MatchFun) ->
    case arizona_parse_transform:parse_transform(parse_forms(Source), []) of
        {error, [{_File, [{_Line, arizona_parse_transform, Reason}]}], []} ->
            ?assert(MatchFun(Reason));
        _ ->
            error(expected_parse_error)
    end.

split_forms(Tokens) ->
    split_forms(Tokens, [], []).

split_forms([], [], Acc) ->
    lists:reverse(Acc);
split_forms([], Current, Acc) ->
    lists:reverse([lists:reverse(Current) | Acc]);
split_forms([{dot, _} = Dot | Rest], Current, Acc) ->
    split_forms(Rest, [], [lists:reverse([Dot | Current]) | Acc]);
split_forms([Token | Rest], Current, Acc) ->
    split_forms(Rest, [Token | Current], Acc).

%% A listener naming `arizona_error_template` reaches this backend for a terminal
%% route's crash: the plain-text report, then the request ID.
error_template_answers_the_crash_text(Config) when is_list(Config) ->
    {ContentType, Body} = arizona_terminal:error_template(#{
        request_id => ~"rid-1",
        error_info => #{
            class => error,
            reason => boom,
            stacktrace => [],
            handler => arizona_terminal_template_SUITE,
            backend => arizona_terminal
        }
    }),
    ?assertEqual(~"text/plain; charset=utf-8", ContentType),
    ?assertNotEqual(nomatch, binary:match(Body, ~"boom")),
    ?assertMatch({match, _}, re:run(Body, ~"\nRequest ID: rid-1\n$")).
