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
  deadlines, new important letters, and a few older ones a day to clean up.
  """

  use GenServer

  alias Ebox.{Attention, Evaluate, Letter}

  @scope :mu
  @group {:mu_system, "ebox"}
  @search_limit 50

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The ref of a letter."
  def ref(%Letter{source: source, mailbox_id: mailbox_id, id: id}),
    do: "ebox:message:#{source}/#{mailbox_id}/#{id}"

  @doc "The letter a ref names, or nil."
  def find(archive, ref) do
    with "ebox:message:" <> id <- ref,
         [source, mailbox_id, message_id] when message_id != "" <-
           String.split(id, "/", parts: 3) do
      Letter.find(archive, Letter.key(source, mailbox_id, message_id))
    else
      _ -> nil
    end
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
       home: opts[:home]
     }}
  end

  @impl true
  def handle_call({:mu, 1, request}, _from, state) do
    reply =
      try do
        answer(request, state)
      rescue
        e -> {:error, Exception.message(e)}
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

  defp answer({:render, ref, view}, s) when view in ["chip", "card"] do
    case find(s.archive, ref) do
      nil -> {:error, :unknown_ref}
      letter -> {:ok, render(letter, view)}
    end
  end

  defp answer({:locate, ref}, s) do
    case find(s.archive, ref) do
      nil -> {:error, :unknown_ref}
      letter -> {:ok, s.url.(letter.key)}
    end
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
