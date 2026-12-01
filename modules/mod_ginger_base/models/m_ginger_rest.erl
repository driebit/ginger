%% @doc Model for REST representations of Zotonic resources.
-module(m_ginger_rest).

-export([
    m_find_value/3,
    m_to_list/2,
    m_value/2,
    rsc/2,
    with_edges/2,
    with_edges/3,
    translations/2
]).

-type language() :: atom().
-type translations() :: [{language(), binary()}].
-type resource_properties() :: map().

-include_lib("zotonic.hrl").
-include_lib("stdlib/include/qlc.hrl").


m_find_value(resource, #m{value = undefined} = M, _Context) ->
    M#m{value = [resource]};
m_find_value(Id, #m{value = [resource]} = M, Context) ->
    case m_rsc:rid(Id, Context) of
        undefined -> undefined;
        RId -> M#m{value = [resource, RId]}
    end;
m_find_value(with_edges, #m{value = [resource, Id]} = M, _Context) ->
    M#m{value = [resource, Id, with_edges]};
m_find_value(json, #m{value = [resource, Id, with_edges]}, Context) ->
    jsx:encode(with_edges(rsc(Id, Context), Context));
m_find_value(json, #m{value = [resource, Id]}, Context) ->
    jsx:encode(rsc(Id, Context)).

m_to_list(_, _Context) ->
    [].

m_value(_Source, _Context) ->
    undefined.


%% @doc Get REST resource properties.
-spec rsc(m_rsc:resource(), z:context()) -> resource_properties() | undefined.
rsc(Id, Context) ->
    rsc(Id, mediaclasses(Context), Context).

%% @doc Get REST resource properties, using a precomputed list of mediaclasses.
-spec rsc(m_rsc:resource(), [binary()], z:context()) -> resource_properties() | undefined.
rsc(Id, Mediaclasses, Context) when is_integer(Id) ->
    Rsc = #{ <<"id">> => Id
           , <<"name">> => m_rsc:p(Id, name, null, Context)
           , <<"title">> => translations(Id, title, Context)
           , <<"subtitle">> => translations(Id, subtitle, Context)
           , <<"body">> => translations(Id, body, Context)
           , <<"summary">> => translations(Id, summary, Context)
           , <<"path">> => m_rsc:p(Id, page_url, Context)
           , <<"publication_date">> => m_rsc:p(Id, publication_start, null, Context)
           , <<"categories">> => proplists:get_value(is_a, m_rsc:p(Id, category, Context))
           , <<"properties">> => custom_props(Id, Context)
           , <<"blocks">> => blocks(Id, Context)
           },
    with_media(Rsc, Mediaclasses, Context);
rsc(UniqueName, Mediaclasses, Context) ->
    case m_rsc:name_to_id(UniqueName, Context) of
        {ok, Id} ->
            rsc(Id, Mediaclasses, Context);
        _ ->
            undefined
    end.

%% @doc Add all edges to resource.
-spec with_edges(map(), z:context()) -> map().
with_edges(Rsc = #{<<"id">> := Id}, Context) ->
    Mediaclasses = mediaclasses(Context),
    Edges = lists:flatmap(
        fun({Predicate, PredicateEdges}) ->
                [
                 #{
                   <<"predicate_name">> => Predicate,
                   <<"resource">> => rsc(proplists:get_value(object_id, Edge), Mediaclasses, Context)
                  } || Edge <- lists:reverse(PredicateEdges),
                       m_rsc:is_visible(proplists:get_value(object_id, Edge), Context)
                ]
        end,
        m_edge:get_edges(Id, Context)),
    Rsc#{<<"edges">> => Edges}.

%% @doc Add edges of specific predicates to resource.
-spec with_edges(map(), [atom()], z:context()) -> map().
with_edges(Rsc = #{<<"id">> := Id}, Predicates, Context) ->
    Mediaclasses = mediaclasses(Context),
    Edges = lists:flatmap(
        fun(Predicate) ->
            #rsc_list{list = Objects} = m_rsc:o(Id, Predicate, Context),
            [
                #{
                    <<"predicate_name">> => Predicate,
                    <<"resource">> => rsc(Object, Mediaclasses, Context)
                } || Object <- Objects
            ]
        end,
        Predicates
    ),
    Rsc#{<<"edges">> => Edges}.

%% @doc Get resource translations.
-spec translations(atom() | {trans, proplists:proplist()}, z:context()) -> translations().
translations({trans, Translations}, Context) ->
    [{Key, show_media(Value, Context)} || {Key, Value} <- Translations];
translations(undefined, Context) ->
    [{z_trans:default_language(Context), <<"">>}];
translations(Value, Context) ->
    [{z_trans:default_language(Context), show_media(Value, Context)}].

show_media(Value, Context) ->
    case filter_show_media:show_media(Value, Context) of
        Result when is_binary(Result) ->
            Result;
        Result when is_list(Result) ->
            binary:list_to_bin(lists:flatten(Result))
    end.

%% @doc Get resource property translations.
-spec translations(m_rsc:resource(), atom(), z:context()) -> translations().
translations(Id, Property, Context) ->
    translations(m_rsc:p(Id, Property, <<>>, Context), Context).

%% @doc Get resource custom properties as defined in the site's config.
-spec custom_props(m_rsc:resource(), z:context()) -> resource_properties() | null.
custom_props(Id, Context) ->
    case m_site:get(types, Context) of
        undefined ->
            null;
        CustomProps ->
            case maps:fold(
                fun(PropName, TypeModule, Acc) ->
                    Value = m_rsc:p(Id, PropName, Context),
                    case z_utils:is_empty(Value) of
                        true ->
                            Acc;
                        false ->
                            Acc#{PropName => TypeModule:encode(Value)}
                    end
                end,
                #{},
                CustomProps
            ) of
                Map when map_size(Map) =:= 0 ->
                    null;
                CustomPropsValues ->
                    CustomPropsValues
            end
    end.

-spec with_media(map(), [atom()], z:context()) -> map().
with_media(Rsc = #{<<"id">> := Id}, Mediaclasses, Context) ->
    case m_media:get(Id, Context) of
        undefined ->
            Rsc;
        Medium ->
            case proplists:get_value(mime, Medium) of
                <<"image", _Rest/binary>> ->
                    Rsc#{<<"media">> => image_urls(Id, Mediaclasses, Context)};
                <<"text/html-oembed">> ->
                    case proplists:get_value(oembed, Medium) of
                        undefined ->
                            Rsc;
                        EmbeddedInfo ->
                            Url = proplists:get_value(html, EmbeddedInfo),
                            Height = proplists:get_value(height, EmbeddedInfo, null),
                            Width = proplists:get_value(width, EmbeddedInfo, null),
                            Rsc#{<<"media">> => #{url => Url, width => Width, height => Height}}
                    end;
                <<"text/html-video-embed">> ->
                    case proplists:get_value(video_embed_code, Medium) of
                        undefined ->
                            Rsc;
                        EmbedCode ->
                            Url = EmbedCode,
                            Height = proplists:get_value(preview_height, Medium, null),
                            Width = proplists:get_value(preview_width, Medium, null),
                            Rsc#{<<"media">> => #{url => Url, width => Width, height => Height}}
                    end;
                _ ->
                    Rsc
            end
    end.

%% @doc Create a list of maps containing the given mediaclasses and corresponding URLs
-spec image_urls(m_rsc:resource(), [binary()], z:context()) -> [map()].
image_urls(RscId, Mediaclasses, Context) ->
    lists:foldr(
      fun(Class, Acc) ->
              Opts = [{use_absolute_url, true}, {mediaclass, Class}],
              case z_media_tag:url(RscId, Opts, Context) of
                  {ok, Url} ->
                      [#{mediaclass => Class, url => Url} | Acc];
                  _ ->
                      Acc
              end
      end, [], Mediaclasses).

%% @doc Get all mediaclasses for the site.
-spec mediaclasses(z:context()) -> [atom()].
mediaclasses(Context) ->
    Site = z_context:site(Context),
    Q = qlc:q([ R#mediaclass_index.key#mediaclass_index_key.mediaclass
                || R <- ets:table(?MEDIACLASS_INDEX),
                   R#mediaclass_index.key#mediaclass_index_key.site == Site
              ]
             ),
    lists:filter(
      fun
          (<<"admin-", _/bytes>>) ->
              false;
          (_) ->
              true
      end,
      lists:usort(qlc:eval(Q))
     ).

%% @doc Get resource blocks.
-spec blocks(m_rsc:resource(), z:context()) -> [map()].
blocks(Id, Context) ->
    case m_rsc:p(Id, blocks, [], Context) of
        <<>> ->
            [];
        Blocks ->
            [block(Block, Context) || Block <- Blocks]
    end.

%% @doc Maybe translate each block property.
-spec block(proplists:proplist(), z:context()) -> map.
block(Block, Context) ->
    #{
        <<"type">> => proplists:get_value(type, Block),
        <<"name">> => proplists:get_value(name, Block),
        <<"title">> => translations(proplists:get_value(title, Block), Context),
        <<"subtitle">> => translations(proplists:get_value(subtitle, Block), Context),
        <<"body">> => translations(proplists:get_value(body, Block), Context),
        <<"rsc_id">> => proplists:get_value(rsc_id, Block, null),
        <<"properties">> => custom_block_props(Block, Context)
    }.

%% @doc Get block custom properties as defined in the site's config.
custom_block_props(Block, Context) ->
    case m_site:get(block_types, Context) of
        undefined ->
            null;
        CustomProps ->
            case maps:fold(
                fun(PropName, TypeModule, Acc) ->
                    case proplists:get_value(PropName, Block, undefined) of
                        undefined ->
                            Acc;
                        Value ->
                            Acc#{PropName => TypeModule:encode(Value)}
                    end
                end,
                #{},
                CustomProps
            ) of
                Map when map_size(Map) =:= 0 ->
                    null;
                CustomPropsValues ->
                    CustomPropsValues
            end
    end.
