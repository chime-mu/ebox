defmodule Ebox.Web.Host do
  @moduledoc """
  Ebox's door for a host that draws several systems together (protocol
  version 2 of `~/Workspace/management/ARCHITECTURE.md`). One process,
  joined to `:pg` scope `:mu`, group `{:mu_system, "ebox"}`, answering
  `{:mu, 2, request}`. Without distribution it is only registered locally
  and no host finds it; the web app works the same either way.

  Ebox owns the kind `message`, with refs
  `ebox:message:<source>/<mailboxId>/<message.id>` (see
  `docs/interface-archive.md`), and implements:

  - `drawable` and `page`: `chip`, `card` and `page` (`Ebox.Web.Fragment`)
  - `documents`: the letter's files, by number, for the host to frame
  - `attention`: `Ebox.Attention.list/2`
  - `searchable`: sender and subject
  - `observable`: `changed/1` tells the hosts when a letter changed
  - `styled`: the page's own look (`Ebox.Web.Style`)

  On a page the owner can file the letter (`arkiver`), add a reminder
  (`husk`) and let Claude read it (`laes`), through `Ebox.Actions`, as in
  Ebox's own app. Those talk to the services, Apple Reminders or Claude,
  so they run beside this process, which keeps answering.
  """

  use GenServer

  alias Ebox.{Actions, Attention, Letter, Triage}
  alias Ebox.Web.{Fragment, Html}

  @scope :mu
  @group {:mu_system, "ebox"}
  @hosts :mu_hosts
  @search_limit 50
  @reindex_after_ms 5_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The ref of a letter."
  def ref(%Letter{source: source, mailbox_id: mailbox_id, id: id}),
    do: "ebox:message:#{source}/#{mailbox_id}/#{id}"

  @doc """
  Tells every listening host that the letter changed, so open pages draw
  it again. Does nothing when no host scope is running.
  """
  def changed(%Letter{} = letter) do
    if Process.whereis(@scope) do
      for pid <- :pg.get_members(@scope, @hosts), do: send(pid, {:mu, 2, {:changed, ref(letter)}})
    end

    :ok
  end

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
       conns: opts[:conns] || (&Ebox.Web.Conns.get/0),
       index: %{},
       indexed_at: nil,
       reading: MapSet.new()
     }}
  end

  @impl true
  def handle_call({:mu, 2, {:send, ref, message, args}}, from, s) when is_map(args) do
    case lookup(s, ref) do
      {nil, s} -> {:reply, {:error, "Ebox kender ikke brevet #{ref}"}, s}
      {letter, s} -> send_message(letter, message, args, from, s)
    end
  end

  def handle_call({:mu, 2, request}, _from, state) do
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

  @impl true
  def handle_info({:read, key}, s), do: {:noreply, %{s | reading: MapSet.delete(s.reading, key)}}
  def handle_info(_, s), do: {:noreply, s}

  # ── class side ───────────────────────────────────────────────────────

  defp call(:describe, s) do
    describe = %{
      "name" => "ebox",
      "title" => "Ebox (e-Boks og Digital Post)",
      "kinds" => ["message"],
      "protocols" => %{
        "drawable" => 1,
        "page" => 1,
        "documents" => 1,
        "attention" => 1,
        "searchable" => 1,
        "observable" => 1,
        "styled" => 1
      },
      "views" => ["chip", "card", "page"],
      "queries" => ["attention", "search"],
      "messages" => []
    }

    {{:ok, if(s.home, do: Map.put(describe, "home", s.home), else: describe)}, s}
  end

  defp call(:style, s), do: {{:ok, Ebox.Web.Style.css()}, s}

  defp call({:query, "attention", _params}, s) do
    today = Date.utc_today()

    items =
      for {l, why, due} <- Attention.list(s.archive, today) do
        values(l, today)
        |> Map.merge(%{"why" => why, "due" => due && Date.to_iso8601(due)})
      end

    {{:ok, items}, s}
  end

  defp call({:query, "search", params}, s) when is_map(params) do
    today = Date.utc_today()
    words = to_string(params["q"] || "") |> String.downcase() |> String.split()

    items =
      s.archive
      |> Letter.all()
      |> Enum.filter(fn l ->
        text = String.downcase("#{l.sender} #{l.title}")
        Enum.all?(words, &String.contains?(text, &1))
      end)
      |> Enum.sort_by(&Date.to_gregorian_days(&1.received_at || ~D[1970-01-01]), :desc)
      |> Enum.take(@search_limit)
      |> Enum.map(&values(&1, today))

    {{:ok, items}, s}
  end

  defp call({:query, _name, _params}, s), do: {{:error, :unknown_query}, s}

  # ── instance side: lookups by ref go through the index ──────────────

  defp call({:render, ref, view, state}, s) do
    case lookup(s, ref) do
      {nil, s} -> {{:error, :unknown_ref}, s}
      {letter, s} -> {render(letter, view, state, s), s}
    end
  end

  defp call({:fetch, ref, n}, s) when is_integer(n) do
    case lookup(s, ref) do
      {nil, s} -> {{:error, :unknown_ref}, s}
      {letter, s} -> {fetch(letter, n), s}
    end
  end

  defp call({:locate, ref}, s) do
    case lookup(s, ref) do
      {nil, s} -> {{:error, :unknown_ref}, s}
      {letter, s} -> {{:ok, s.url.(letter.key)}, s}
    end
  end

  defp call(_, s), do: {{:error, :unsupported}, s}

  # The values from "Tegninger og værdier" that a letter has.
  defp values(l, today) do
    %{
      "ref" => ref(l),
      "title" => l.title,
      "date" => l.received_at && Date.to_iso8601(l.received_at),
      "status" => Fragment.status(l, today)
    }
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp render(l, "chip", _state, _s), do: {:ok, Fragment.chip(l)}
  defp render(l, "card", _state, _s), do: {:ok, Fragment.card(l)}

  defp render(l, "page", state, s),
    do: {:ok, page(l, state, s)}

  defp render(_, _, _, _), do: {:error, :unknown_view}

  defp page(l, state, s, opts \\ []) do
    ctx = Triage.context(s.archive, l)
    Fragment.page(l, ctx, state, Keyword.put(opts, :reading, l.key in s.reading))
  end

  # The same files as Ebox's own `/letter/:key/file/:n`; the host decides
  # how to show them.
  defp fetch(l, n) do
    with path when is_binary(path) <- n >= 0 && Enum.at(Letter.file_paths(l), n),
         {:ok, data} <- File.read(path) do
      name = Enum.at(l.files, n)["name"]
      {:ok, %{"type" => Html.file_type(name), "name" => Html.file_label(name), "data" => data}}
    else
      _ -> {:error, :unknown_document}
    end
  end

  # ── messages ─────────────────────────────────────────────────────────

  defp send_message(letter, "arkiver", args, from, s) do
    archive = s.archive
    conns = s.conns

    beside(from, fn ->
      case Actions.file(archive, letter, args, conns) do
        {:ok, _path, _rule?} ->
          {:ok, {:done, %{}}}

        {:error, reason} ->
          error =
            case reason do
              :no_folder -> "Vælg en mappe, eller skriv navnet på en ny."
              %{__exception__: true} = e -> "Det lykkedes ikke: " <> Exception.message(e)
              other -> "Det lykkedes ikke: " <> inspect(other)
            end

          {:ok, {:draw, Fragment.page(letter, Triage.context(archive, letter), %{}, error: error, values: args)}}
      end
    end)

    {:noreply, s}
  end

  defp send_message(letter, "husk", _args, from, s) do
    link = s.url.(letter.key)

    beside(from, fn ->
      case Actions.remind(letter, link) do
        {:ok, _} -> {:ok, :done}
        {:error, e} -> {:error, "Påmindelsen kunne ikke oprettes: " <> message(e)}
      end
    end)

    {:noreply, s}
  end

  # Claude takes tens of seconds: answer at once, and tell the hosts when
  # the reading is there.
  defp send_message(letter, "laes", _args, _from, s) do
    if letter.key in s.reading do
      {:reply, {:ok, :done}, s}
    else
      me = self()

      Task.start(fn ->
        Actions.evaluate(letter)
        send(me, {:read, letter.key})
        changed(letter)
      end)

      changed(letter)
      {:reply, {:ok, :done}, %{s | reading: MapSet.put(s.reading, letter.key)}}
    end
  end

  defp send_message(_letter, message, _args, _from, s),
    do: {:reply, {:error, "Ebox kender ikke beskeden #{inspect(message)}"}, s}

  defp beside(from, fun) do
    Task.start(fn ->
      reply =
        try do
          fun.()
        rescue
          e -> {:error, Exception.message(e)}
        end

      GenServer.reply(from, reply)
    end)
  end

  defp message(%{__exception__: true} = e), do: Exception.message(e)
  defp message(other), do: inspect(other)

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
end
