defmodule Ebox.Web.Host do
  @moduledoc """
  Ebox's door for a host that draws several systems together (protocol
  version 1 of `~/Workspace/management/ARCHITECTURE.md`). One process,
  joined to `:pg` scope `:mu`, group `{:mu_system, "ebox"}`, answering
  `{:mu, 1, request}`. Without distribution it is only registered locally
  and no host finds it; the web app works the same either way.

  Ebox owns the kind `message`, with refs
  `ebox:message:<source>/<mailboxId>/<message.id>` (see
  `docs/interface-archive.md`). It declares no actions.

  What needs the owner (`:attention`) is `Ebox.Attention.list/2`: near
  the last 60 days, near deadlines, and a few older letters to clean up.
  """

  use GenServer

  alias Ebox.{Attention, Evaluate, Letter}

  @scope :mu
  @group {:mu_system, "ebox"}
  @search_limit 50
  @reindex_after_ms 5_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The ref of a letter."
  def ref(%Letter{source: source, mailbox_id: mailbox_id, id: id}),
    do: "ebox:message:#{source}/#{mailbox_id}/#{id}"

  @impl true
  def init(opts) do
    case :pg.start(@scope) do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    :ok = :pg.join(@scope, @group, self())

    {:ok,
     %{
       archive: Keyword.fetch!(opts, :archive),
       url: Keyword.fetch!(opts, :url),
       home: opts[:home],
       index: %{},
       indexed_at: nil
     }}
  end

  @impl true
  def handle_call({:mu, 1, request}, _from, state) do
    {reply, state} =
      try do
        call(request, state)
      rescue
        e -> {{:error, Exception.message(e)}, state}
      end

    {:reply, reply, state}
  end

  def handle_call({:mu, _version, _request}, _from, state),
    do: {:reply, {:error, :unsupported}, state}

  defp answer(:describe, s) do
    describe = %{
      "name" => "ebox",
      "title" => "Ebox (e-Boks og Digital Post)",
      "kinds" => ["message"],
      "actions" => []
    }

    {:ok, if(s.home, do: Map.put(describe, "home", s.home), else: describe)}
  end

  defp answer(:attention, s) do
    items =
      for {l, why, due} <- Attention.list(s.archive) do
        %{"ref" => ref(l), "why" => why, "due" => due && Date.to_iso8601(due)}
      end

    {:ok, items}
  end

  defp answer({:search, query}, s) when is_binary(query) do
    words = query |> String.downcase() |> String.split()

    refs =
      s.archive
      |> Letter.all()
      |> Enum.filter(fn l ->
        text = String.downcase("#{l.sender} #{l.title}")
        Enum.all?(words, &String.contains?(text, &1))
      end)
      |> Enum.sort_by(&Date.to_gregorian_days(&1.received_at || ~D[1970-01-01]), :desc)
      |> Enum.take(@search_limit)
      |> Enum.map(&ref/1)

    {:ok, refs}
  end

  defp answer({:act, _action, _ref}, _), do: {:error, "Ebox har ingen handlinger"}
  defp answer(_, _), do: {:error, :unsupported}

  # Lookups by ref go through the index, which they keep up to date.
  defp call({:render, ref, view}, s) when view in ["chip", "card"] do
    case lookup(s, ref) do
      {nil, s} -> {{:error, :unknown_ref}, s}
      {letter, s} -> {{:ok, render(letter, view)}, s}
    end
  end

  defp call({:locate, ref}, s) do
    case lookup(s, ref) do
      {nil, s} -> {{:error, :unknown_ref}, s}
      {letter, s} -> {{:ok, s.url.(letter.key)}, s}
    end
  end

  defp call(request, s), do: {answer(request, s), s}

  # Where each letter's .json is, by key. A lookup reads only that file. When
  # it is not there (filed elsewhere, or new since), the index is made again
  # from the archive. For refs it has never seen, at most once every few
  # seconds, so refs that do not exist cannot make every call read the whole
  # archive.
  defp lookup(s, ref) do
    with key when is_binary(key) <- key(ref) do
      case load(s.index[key], key) do
        nil ->
          s = reindex(s, Map.has_key?(s.index, key))
          {load(s.index[key], key), s}

        letter ->
          {letter, s}
      end
    else
      _ -> {nil, s}
    end
  end

  defp key("ebox:message:" <> id) do
    case String.split(id, "/", parts: 3) do
      [source, mailbox_id, message_id] when message_id != "" ->
        Letter.key(source, mailbox_id, message_id)

      _ ->
        nil
    end
  end

  defp key(_), do: nil

  defp load(nil, _key), do: nil

  defp load(path, key) do
    case Letter.load(path) do
      {:ok, %Letter{key: ^key} = letter} -> letter
      _ -> nil
    end
  end

  # A letter the index knows but no longer finds has moved: always look again.
  defp reindex(s, moved?) do
    now = System.monotonic_time(:millisecond)

    if (not moved? and s.indexed_at) && now - s.indexed_at < @reindex_after_ms do
      s
    else
      index = Map.new(Letter.all(s.archive), &{&1.key, &1.json_path})
      %{s | index: index, indexed_at: now}
    end
  end

  defp render(l, "chip") do
    ~s(<span class="mu-chip"><span class="mu-title">#{e(l.title)}</span> ) <>
      ~s(<span class="mu-meta">#{e(l.sender)}</span></span>)
  end

  defp render(l, "card") do
    today = Date.utc_today()
    due = Evaluate.respond_by(l)

    status =
      [
        due &&
          {if(Evaluate.urgent?(l, today), do: "bad", else: "warn"), "Svarfrist #{short(due)}"},
        not l.read && {"warn", "Ulæst"},
        Letter.in_inbox?(l) && {"ok", "I indbakken"}
      ]
      |> Enum.filter(& &1)
      |> Enum.map_join(" ", fn {tone, text} ->
        ~s(<span class="mu-status mu-status--#{tone}">#{e(text)}</span>)
      end)

    """
    <div class="mu-card">
      <div class="mu-title">#{e(l.title)}</div>
      <div class="mu-meta">#{e(l.sender)}, #{e(l.mailbox)}#{if l.received_at, do: ", modtaget " <> long(l.received_at), else: ""}</div>
      #{status}
    </div>
    """
  end

  defp short(%Date{day: d, month: m}), do: "#{d}/#{m}"
  defp long(%Date{} = date), do: "#{date.day}/#{date.month} #{date.year}"

  defp e(nil), do: ""
  defp e(text), do: text |> to_string() |> Plug.HTML.html_escape()
end
