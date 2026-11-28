defmodule Ebox.Web.Fragment do
  @moduledoc """
  A letter drawn for a host, in its dialect (`~/Workspace/management/ARCHITECTURE.md`,
  "Tegnedialekten"): only the host's `mu-*` classes, no scripts, styles or
  frames, and all text escaped, as letters come from outside.

  - `chip`: subject and sender on one line
  - `card`: subject, sender, mailbox and status
  - `page`: the whole letter, as Ebox's own letter page shows it: facts,
    deadline, Claude's reading, filing and the other actions, and the
    letter's files as tabs (`state` `"fil"`) above the document, which the
    host frames (`data-mu-doc`)
  """

  alias Ebox.{Evaluate, Letter}

  def chip(l) do
    ~s(<span class="mu-chip"><span class="mu-title">#{e(l.title)}</span> ) <>
      ~s(<span class="mu-meta">#{e(l.sender)}</span></span>)
  end

  def card(l, today \\ Date.utc_today()) do
    """
    <div class="mu-card">
      <div class="mu-title">#{e(l.title)}</div>
      <div class="mu-meta">#{e(l.sender)}, #{e(l.mailbox)}#{if l.received_at, do: ", modtaget " <> long(l.received_at), else: ""}</div>
      #{statuses(l, today)}
    </div>
    """
  end

  @doc """
  The whole letter. `ctx` is `Ebox.Triage.context/2`. Options: `:error`
  (shown above the filing form), `:values` (the form's fields to keep),
  `:reading` (Claude is reading it now).
  """
  def page(l, ctx, state, opts \\ [], today \\ Date.utc_today()) do
    eval = Letter.evaluation(l) || %{}
    n = file_index(l, state)

    folder = if Letter.in_inbox?(l), do: "Indbakke", else: Enum.join(l.folder, "/")
    received = if l.received_at, do: ", modtaget #{long(l.received_at)}", else: ""

    """
    <div class="mu-card">
      <div class="mu-title">#{e(l.title)}</div>
      <div class="mu-meta">Fra #{e(l.sender)} til #{e(l.mailbox)} i #{system(l)}#{received}, i mappen #{e(folder)}</div>
      #{statuses(l, today)}
      #{deadline(l, eval, today)}
      #{reading(eval, opts[:reading])}
      #{filing(l, ctx, eval, opts)}
      #{buttons(l, eval, opts[:reading])}
      #{document(l, n)}
    </div>
    """
  end

  @doc "The file shown, from `state` `\"fil\"`, or the letter itself."
  def file_index(l, state) do
    case Integer.parse(to_string((state || %{})["fil"] || "0")) do
      {n, ""} when n >= 0 and n < length(l.files) -> n
      _ -> 0
    end
  end

  @doc "The letter's status as the host's values: `bad`, `warn` or nil."
  def status(l, today \\ Date.utc_today()) do
    cond do
      Evaluate.urgent?(l, today) -> "bad"
      not l.read -> "warn"
      true -> nil
    end
  end

  defp statuses(l, today) do
    due = Evaluate.respond_by(l)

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
  end

  defp deadline(l, eval, today) do
    case Evaluate.respond_by(l) do
      nil ->
        ""

      due ->
        basis =
          cond do
            l.reply_by -> "Svarfristen er sat i Digital Post."
            eval["respondByBasis"] -> eval["respondByBasis"]
            true -> nil
          end

        ~s(<p class="mu-label">Svar senest #{long(due)}, #{when_text(due, today)}</p>) <>
          if(basis, do: ~s(<p class="mu-meta">#{e(basis)}</p>), else: "")
    end
  end

  defp when_text(due, today) do
    case Date.diff(due, today) do
      0 -> "i dag"
      1 -> "i morgen"
      -1 -> "i går"
      d when d > 1 -> "om #{d} dage"
      d -> "for #{-d} dage siden"
    end
  end

  defp reading(_eval, true),
    do: ~s(<p class="mu-label">Claudes læsning</p><p>Claude læser brevet nu.</p>)

  defp reading(eval, _) when map_size(eval) == 0,
    do: ~s(<p class="mu-label">Claudes læsning</p><p>Claude har ikke læst brevet endnu.</p>)

  defp reading(eval, _) do
    importance =
      if eval["important"],
        do: "Vigtigt. #{eval["importance"]}",
        else: "Ikke vigtigt. #{eval["importance"]}"

    todo =
      if eval["action"] in [nil, ""], do: "Intet at gøre.", else: "At gøre: #{eval["action"]}"

    ~s(<p class="mu-label">Claudes læsning</p>) <>
      ~s(<p>#{e(eval["summary"])}</p><p>#{e(String.trim(importance))}</p><p>#{e(todo)}</p>)
  end

  # Filing, as in Ebox's own app: an existing folder or a new one, and
  # optionally a rule for the letters to come.
  defp filing(l, ctx, eval, opts) do
    if Letter.in_inbox?(l) do
      values = opts[:values] || %{}
      error = if opts[:error], do: ~s(<p class="mu-error">#{e(opts[:error])}</p>), else: ""

      chosen = values["folder"] || default_folder(ctx)
      new_folder = values["new_folder"] || new_folder_value(ctx)
      rule = values["rule"] || if(eval["recurring"] == true and is_nil(ctx.rule), do: "subject")

      ~s(<p class="mu-label">Arkivér</p>) <>
        error <>
        ~s(<form class="mu-form" data-mu-send="arkiver">) <>
        ~s(<label class="mu-label">Læg i <select name="folder">#{folder_options(ctx.folders, chosen)}</select></label>) <>
        ~s[<label class="mu-label">Ny mappe (ved "Ny mappe…") <input name="new_folder" value="#{e(new_folder)}" placeholder="Navn eller Over/Navn"></label>] <>
        ~s(<label class="mu-label">Hvilke breve <select name="rule">#{rule_options(l, rule)}</select></label>) <>
        ~s(<button class="mu-button">Arkivér</button></form>) <>
        hints(l, ctx, eval)
    else
      ""
    end
  end

  defp default_folder(%{suggested: [_ | _] = s, folders: folders}),
    do: if(s in folders, do: Enum.join(s, "/"), else: "__new__")

  defp default_folder(_), do: ""

  defp new_folder_value(%{suggested: [_ | _] = s, folders: folders}),
    do: if(s in folders, do: "", else: Enum.join(s, "/"))

  defp new_folder_value(_), do: ""

  defp folder_options(folders, chosen) do
    option = fn value, label ->
      sel = if value == chosen, do: " selected", else: ""
      ~s(<option value="#{e(value)}"#{sel}>#{e(label)}</option>)
    end

    option.("", "Vælg en mappe") <>
      Enum.map_join(folders, "", &option.(Enum.join(&1, "/"), Enum.join(&1, "/"))) <>
      option.("__new__", "Ny mappe…")
  end

  defp rule_options(l, rule) do
    [{"", "kun dette brev"}, {"subject", "dette og fremtidige som det"},
     {"sender", "alt fra #{l.sender}"}]
    |> Enum.map_join("", fn {value, label} ->
      sel = if value == (rule || ""), do: " selected", else: ""
      ~s(<option value="#{value}"#{sel}>#{e(label)}</option>)
    end)
  end

  defp hints(l, ctx, eval) do
    [
      ctx.rule && "Breve som dette blev lagt i #{Enum.join(ctx.rule["folder"], "/")} før.",
      eval["recurring"] && is_nil(ctx.rule) &&
        "Claude mener, det kommer jævnligt. \"Dette og fremtidige\" laver en regel, så de næste arkiveres uden at spørge.",
      match?([_ | _], ctx.suggested) and ctx.suggested not in ctx.folders &&
        "Claude foreslår en ny mappe, #{Enum.join(ctx.suggested, "/")}. Den oprettes også i #{system(l)}."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.map_join("", &~s(<p class="mu-meta">#{e(&1)}</p>))
  end

  defp buttons(l, eval, reading?) do
    reminder = l.meta["reminder"]

    remind =
      ~s(<button class="mu-button mu-button--quiet" data-mu-send="husk">#{if reminder, do: "Påmind mig igen", else: "Påmind mig"}</button>)

    read =
      if reading?,
        do: "",
        else:
          ~s( <button class="mu-button mu-button--quiet" data-mu-send="laes">#{if eval == %{}, do: "Lad Claude læse det", else: "Læs igen"}</button>)

    set =
      if reminder,
        do:
          ~s(<p class="mu-meta">Påmindelse sat#{if reminder["due"], do: " til " <> e(reminder["due"]), else: ""}.</p>),
        else: ""

    ~s(<p>#{remind}#{read}</p>) <> set
  end

  defp document(%Letter{files: []}, _),
    do: ~s(<p class="mu-meta">Der blev ikke hentet nogen filer til dette brev.</p>)

  defp document(l, n) do
    tabs =
      if length(l.files) > 1 do
        items =
          l.files
          |> Enum.with_index()
          |> Enum.map_join("", fn {f, i} ->
            label = if i == 0, do: "Brev", else: Ebox.Web.Html.file_label(f["name"])
            class = if i == n, do: "mu-tab mu-tab--active", else: "mu-tab"
            ~s(<a class="#{class}" data-mu-state="fil=#{i}">#{e(label)}</a>)
          end)

        ~s(<nav class="mu-tabs">#{items}</nav>)
      else
        ""
      end

    tabs <> ~s(<div data-mu-doc="#{n}"></div>)
  end

  defp system(%Letter{source: "digitalpost"}), do: "Digital Post"
  defp system(_), do: "e-Boks"

  defp short(%Date{day: d, month: m}), do: "#{d}/#{m}"
  defp long(%Date{} = date), do: "#{date.day}/#{date.month} #{date.year}"

  defp e(nil), do: ""
  defp e(text), do: text |> to_string() |> Plug.HTML.html_escape()
end
