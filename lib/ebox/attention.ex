defmodule Ebox.Attention do
  @moduledoc """
  What needs the owner today, for a host (see `Ebox.Web.Host`). Ebox's
  own inbox page shows everything; this is the short list.

  - **Recent letters:** every letter received in the last 60 days that is
    still in an inbox (and not routine). It stays until it is filed, also
    when its deadline has long passed.
  - **Deadlines:** older letters whose respond-by date is near or just past
    (`Ebox.Evaluate.urgent?/2`).
  - **Clean-up:** the important letters older than that, always a few at a
    time (5 by default), the newest first, as those are the likeliest to
    still matter. Filing one brings in the next.

  Nothing moves off the list because time passes, except that a letter
  turning 61 days old goes to the clean-up, as all older ones did.

  The number of clean-up letters lives in `ARCHIVE/.ebox/attention.json`:

      {"cleanup": 5}
  """

  alias Ebox.{Evaluate, Letter, Triage}

  @recent_days 60
  @cleanup 5

  def path(archive), do: Path.join([archive, ".ebox", "attention.json"])

  @doc """
  `[{letter, why, due}]`: recent letters and near deadlines in the inbox
  page's order (most pressing first), then the clean-up.
  """
  def list(archive, today \\ Date.utc_today()) do
    cleanup = load(archive)["cleanup"] || @cleanup
    judge = Triage.overview(archive, today).judge

    {now, older} =
      Enum.split_with(judge, &(recent?(&1, today) or Evaluate.urgent?(&1, today)))

    backlog =
      older
      |> Enum.filter(&Evaluate.important?/1)
      |> Enum.sort_by(&Date.to_gregorian_days(&1.received_at || ~D[1970-01-01]), :desc)

    left = length(backlog)

    for(l <- now, do: {l, why(l, today), Evaluate.respond_by(l)}) ++
      for l <- Enum.take(backlog, cleanup), do: {l, "Oprydning, #{left} tilbage", nil}
  end

  defp recent?(%Letter{received_at: nil}, _), do: false
  defp recent?(%Letter{received_at: d}, today), do: Date.diff(today, d) <= @recent_days

  defp why(l, today) do
    cond do
      due = Evaluate.respond_by(l) ->
        if Date.compare(due, today) == :lt,
          do: "Svarfrist var #{due.day}/#{due.month}",
          else: "Svarfrist #{due.day}/#{due.month}"

      Evaluate.important?(l) ->
        "Vigtigt brev"

      true ->
        "Nyt brev"
    end
  end

  defp load(archive) do
    with {:ok, text} <- File.read(path(archive)),
         {:ok, %{} = state} <- JSON.decode(text) do
      state
    else
      _ -> %{}
    end
  end
end
