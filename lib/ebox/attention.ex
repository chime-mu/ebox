defmodule Ebox.Attention do
  @moduledoc """
  What needs the owner today, for a host (see `Ebox.Web.Host`). Ebox's
  own inbox page shows everything; this is the short list.

  - **Deadlines:** letters in an inbox whose respond-by date is near or just
    past (`Ebox.Evaluate.urgent?/2`).
  - **New important letters:** important ones received on or after the
    cut-off date.
  - **Clean-up:** the important letters from before the cut-off, always a
    few at a time (5 by default), the newest first, as those are the
    likeliest to still matter. Filing one brings in the next.

  The cut-off date is set the first time the list is made, so mail that was
  already there counts as clean-up. Both live in `ARCHIVE/.ebox/attention.json`:

      {"since": "2026-11-22", "cleanup": 5}
  """

  alias Ebox.{Evaluate, Letter, Triage}

  @cleanup 5

  def path(archive), do: Path.join([archive, ".ebox", "attention.json"])

  @doc """
  `[{letter, why, due}]`, deadlines first, then new important letters, then
  the clean-up.
  """
  def list(archive, today \\ Date.utc_today()) do
    state = load(archive, today)
    since = Date.from_iso8601!(state["since"])
    judge = Triage.overview(archive, today).judge

    {deadlines, rest} = Enum.split_with(judge, &Evaluate.urgent?(&1, today))
    important = Enum.filter(rest, &Evaluate.important?/1)
    {new, backlog} = Enum.split_with(important, &(received(&1) |> Date.compare(since) != :lt))
    backlog = Enum.sort_by(backlog, &Date.to_gregorian_days(received(&1)), :desc)

    save(archive, state)
    picked = Enum.take(backlog, state["cleanup"] || @cleanup)
    left = length(backlog)

    for(l <- deadlines, do: {l, deadline_why(l, today), Evaluate.respond_by(l)}) ++
      for(l <- new, do: {l, "Vigtigt brev", nil}) ++
      for(l <- picked, do: {l, "Oprydning, #{left} tilbage", nil})
  end

  defp deadline_why(l, today) do
    due = Evaluate.respond_by(l)

    if Date.compare(due, today) == :lt,
      do: "Svarfrist var #{due.day}/#{due.month}",
      else: "Svarfrist #{due.day}/#{due.month}"
  end

  defp received(%Letter{received_at: nil}), do: ~D[1970-01-01]
  defp received(%Letter{received_at: d}), do: d

  defp load(archive, today) do
    with {:ok, text} <- File.read(path(archive)),
         {:ok, %{"since" => _} = state} <- JSON.decode(text) do
      state
    else
      _ -> %{"since" => Date.to_iso8601(today), "cleanup" => @cleanup}
    end
  end

  defp save(archive, state) do
    path = path(archive)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path <> ".part", JSON.encode!(state))
    File.rename!(path <> ".part", path)
  end
end
