defmodule Ebox.Web.Fragment do
  @moduledoc """
  A letter drawn for a host, in its dialect (`~/Workspace/management/ARCHITECTURE.md`,
  "Tegnedialekten"): no scripts, styles or frames, and all text escaped, as
  letters come from outside.

  - `chip`: subject and sender on one line
  - `card`: subject, sender, mailbox and status
  - `page`: the whole letter, as Ebox's own letter page shows it: subject,
    deadline, facts, Claude's reading, filing and the other actions, and
    the letter's files as tabs (`state` `"fil"`) above the document, which
    the host frames (`data-mu-doc`)

  Chip and card use the host's own look (`mu-*`). The page has Ebox's
  look, from its stylesheet (`Ebox.Web.Style`), inside the host's card.
  """

  alias Ebox.{Evaluate, Letter}
  alias Ebox.Web.Html

  def chip(l) do
    ~s(<span class="mu-chip"><span class="mu-title">#{e(l.title)}</span> ) <>
      ~s(<span class="mu-meta">#{e(l.sender)}</span></span>)
  end

  def card(l, today \\ Date.utc_today()) do
    stamps =
      l
      |> stamps(today)
      |> Enum.map_join(" ", fn {tone, text} ->
        ~s(<span class="mu-status mu-status--#{tone}">#{e(text)}</span>)
      end)

    """
    <div class="mu-card">
      <div class="mu-title">#{e(l.title)}</div>
      <div class="mu-meta">#{e(l.sender)}, #{e(l.mailbox)}#{if l.received_at, do: ", modtaget " <> long(l.received_at), else: ""}</div>
      #{stamps}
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

    """
    <article class="mu-card ebox-letter">
      <h2 class="ebox-subject">#{e(l.title)}</h2>
      #{deadline(l, eval, today)}
      #{facts(l, today)}
      #{reading(eval, opts[:reading])}
      #{filing(l, ctx, eval, opts)}
      #{buttons(l, eval, opts[:reading])}
      #{document(l, n)}
    </article>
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

  defp stamps(l, today) do
    due = Evaluate.respond_by(l)

    [
      due &&
        {if(Evaluate.urgent?(l, today), do: "bad", else: "warn"), "Svarfrist #{short(due)}"},
      not l.read && {"warn", "Ulæst"},
      Letter.in_inbox?(l) && {"ok", "I indbakken"}
    ]
    |> Enum.filter(& &1)
  end

  defp deadline(l, eval, today) do
    case Evaluate.respond_by(l) do
      nil ->
        ""

      due ->
        {text, cls} = due_text(due, today)

        basis =
          cond do
            l.reply_by -> "Svarfristen er sat i Digital Post."
            eval["respondByBasis"] -> eval["respondByBasis"]
            true -> nil
          end

        ~s(<p class="ebox-deadline ebox-#{cls}"><strong>Svar senest #{long(due)}</strong><span>#{text}</span></p>) <>
          if(basis, do: ~s(<p class="ebox-basis">#{e(basis)}</p>), else: "")
    end
  end

  # As on Ebox's own page: past, soon (within the urgent days), later, or
  # expired (past by more than the expired days, no longer pressing).
  defp due_text(due, today) do
    days = Date.diff(due, today)

    cond do
      days < -Evaluate.expired_days() -> {"udløbet for #{-days} dage siden", "expired"}
      days == -1 -> {"i går", "late"}
      days < 0 -> {"for #{-days} dage siden", "late"}
      days == 0 -> {"i dag", "late"}
      days == 1 -> {"i morgen", "soon"}
      days <= Evaluate.urgent_days() -> {"om #{days} dage", "soon"}
      true -> {"om #{days} dage", "later"}
    end
  end

  defp facts(l, today) do
    folder = if Letter.in_inbox?(l), do: "Indbakke", else: Enum.join(l.folder, "/")

    stamps =
      Enum.map_join(stamps(l, today), "", fn {tone, text} ->
        ~s(<span class="ebox-stamp ebox-stamp-#{tone}">#{e(text)}</span>)
      end)

    """
    <dl class="ebox-facts">
      <dt>Fra</dt><dd>#{e(l.sender)}</dd>
      <dt>Til</dt><dd>#{e(l.mailbox)}, #{system(l)}</dd>
      <dt>Modtaget</dt><dd>#{if l.received_at, do: long(l.received_at), else: "ukendt"}</dd>
      <dt>Mappe</dt><dd>#{e(folder)}</dd>
      #{if stamps != "", do: ~s(<dt>Status</dt><dd class="ebox-stamps">#{stamps}</dd>), else: ""}
    </dl>
    """
  end

  defp reading(_eval, true),
    do:
      ~s(<section class="ebox-note"><h3>Claudes læsning</h3><p class="ebox-quiet">Claude læser brevet nu.</p></section>)

  defp reading(eval, _) when map_size(eval) == 0,
    do:
      ~s(<section class="ebox-note"><h3>Claudes læsning</h3><p class="ebox-quiet">Claude har ikke læst brevet endnu.</p></section>)

  defp reading(eval, _) do
    importance =
      if eval["important"],
        do: ~s(<p class="ebox-imp"><strong>Vigtigt.</strong> #{e(eval["importance"])}</p>),
        else: ~s(<p class="ebox-notimp"><strong>Ikke vigtigt.</strong> #{e(eval["importance"])}</p>)

    todo =
      if eval["action"] in [nil, ""],
        do: ~s(<p class="ebox-quiet">Intet at gøre.</p>),
        else: ~s(<p class="ebox-todo">#{e(eval["action"])}</p>)

    """
    <section class="ebox-note">
      <h3>Claudes læsning</h3>
      <p>#{e(eval["summary"])}</p>
      #{importance}
      #{todo}
    </section>
    """
  end

  # Filing, as in Ebox's own app: an existing folder or a new one, and
  # optionally a rule for the letters to come. The new folder's field shows
  # only when "Ny mappe…" is chosen, where the host has Ebox's stylesheet.
  defp filing(l, ctx, eval, opts) do
    if Letter.in_inbox?(l) do
      values = opts[:values] || %{}

      error =
        if opts[:error], do: ~s(<p class="ebox-error mu-error">#{e(opts[:error])}</p>), else: ""

      chosen = values["folder"] || default_folder(ctx)
      new_folder = values["new_folder"] || new_folder_value(ctx)
      rule = values["rule"] || if(eval["recurring"] == true and is_nil(ctx.rule), do: "subject")

      error <>
        ~s(<form class="ebox-file" data-mu-send="arkiver">) <>
        ~s(<label>Arkivér i <select name="folder">#{folder_options(ctx.folders, chosen)}</select></label>) <>
        ~s(<label class="ebox-newfolder">Ny mappe <input name="new_folder" value="#{e(new_folder)}" placeholder="Navn eller Over/Navn" autocomplete="off"></label>) <>
        ~s(<select name="rule" aria-label="Hvilke breve">#{rule_options(l, rule)}</select>) <>
        ~s(<button class="ebox-button ebox-primary">Arkivér</button></form>) <>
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
    [
      {"", "kun dette brev"},
      {"subject", "dette og fremtidige som det"},
      {"sender", "alt fra #{l.sender}"}
    ]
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
    |> Enum.map_join("", &~s(<p class="ebox-hint">#{e(&1)}</p>))
  end

  defp buttons(l, eval, reading?) do
    reminder = l.meta["reminder"]

    remind =
      ~s(<button class="ebox-button" data-mu-send="husk">#{if reminder, do: "Påmind mig igen", else: "Påmind mig"}</button>)

    read =
      if reading?,
        do: "",
        else:
          ~s(<button class="ebox-button ebox-quietbutton" data-mu-send="laes">#{if eval == %{}, do: "Lad Claude læse det", else: "Læs igen"}</button>)

    set =
      if reminder,
        do:
          ~s(<span class="ebox-done">Påmindelse sat#{if reminder["due"], do: " til " <> e(reminder["due"]), else: ""}</span>),
        else: ""

    ~s(<p class="ebox-minor">#{remind}#{read}#{set}</p>)
  end

  defp document(%Letter{files: []}, _),
    do: ~s(<p class="ebox-nofiles">Der blev ikke hentet nogen filer til dette brev.</p>)

  defp document(l, n) do
    tabs =
      if length(l.files) > 1 do
        items =
          l.files
          |> Enum.with_index()
          |> Enum.map_join("", fn {f, i} ->
            label = if i == 0, do: "Brev", else: Html.file_label(f["name"])
            class = if i == n, do: "ebox-tab ebox-tab-on", else: "ebox-tab"

            ~s(<a class="#{class}" data-mu-state="fil=#{i}">#{e(label)}<span class="ebox-n">#{e(ext(f["name"]))}</span></a>)
          end)

        ~s(<nav class="ebox-tabs" aria-label="Brev og bilag">#{items}</nav>)
      else
        ""
      end

    tabs <> ~s(<div data-mu-doc="#{n}"></div>)
  end

  defp ext(name), do: name |> Path.extname() |> String.trim_leading(".") |> String.downcase()

  defp system(%Letter{source: "digitalpost"}), do: "Digital Post"
  defp system(_), do: "e-Boks"

  defp short(%Date{day: d, month: m}), do: "#{d}/#{m}"
  defp long(%Date{} = date), do: "#{date.day}/#{date.month} #{date.year}"

  defp e(nil), do: ""
  defp e(text), do: text |> to_string() |> Plug.HTML.html_escape()
end
