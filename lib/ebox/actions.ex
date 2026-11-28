defmodule Ebox.Actions do
  @moduledoc """
  What the owner can do to a letter, for every UI that offers it: Ebox's
  own web app and a host's page (`Ebox.Web.Host`). Each action tells
  listening hosts that the letter changed.
  """

  alias Ebox.{Evaluate, Filing, Letter, Reminders, Rules, Triage}
  alias Ebox.Web.Host

  @doc """
  Files a letter the owner has read into a folder, in the service and
  locally, and marks it read. `params` are the form's fields:

  - `"folder"`: `Parent/Name`, or `"__new__"` to make `"new_folder"`
  - `"rule"`: `"subject"` (this and future ones like it), `"sender"`
    (everything from the sender) or nothing

  Returns `{:ok, path, rule?}` or `{:error, reason}`, where `reason` is
  `:no_folder` or the service's error.
  """
  def file(archive, %Letter{} = letter, params, conns_fun \\ &Ebox.Web.Conns.get/0) do
    new? = params["folder"] == "__new__"
    chosen = if new?, do: params["new_folder"], else: params["folder"]
    names = String.split(chosen || "", "/", trim: true)

    with :ok <- if(names == [], do: {:error, :no_folder}, else: :ok),
         {:ok, conns} <- conns_fun.(),
         {:ok, path} <-
           if(new?, do: Filing.ensure_folder(conns, letter, names), else: {:ok, names}),
         {:ok, _} <- Filing.file(conns, letter, path, "user", read: true) do
      rule =
        case params["rule"] do
          "subject" -> Rules.add(archive, letter, path)
          "sender" -> Rules.add(archive, letter, path, any_subject: true)
          _ -> nil
        end

      Host.changed(letter)
      {:ok, path, rule != nil}
    end
  end

  @doc "Adds an Apple Reminder for the letter, linking to `link`."
  def remind(%Letter{} = letter, link) do
    with {:ok, _} = ok <- Reminders.add(letter, link) do
      Host.changed(letter)
      ok
    end
  end

  @doc "Lets Claude read the letter (again). Slow: tens of seconds."
  def evaluate(%Letter{} = letter) do
    with {:ok, _} = ok <- Evaluate.evaluate(letter, Triage.local_folders(letter)) do
      Host.changed(letter)
      ok
    end
  end

  @doc "Files every routine letter by its rule, as `Ebox.Triage.file_routine/2`."
  def file_routine(archive, conns) do
    results = Triage.file_routine(archive, conns)
    for {l, :ok} <- results, do: Host.changed(l)
    results
  end
end
