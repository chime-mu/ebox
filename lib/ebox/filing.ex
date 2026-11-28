defmodule Ebox.Filing do
  @moduledoc """
  Files a letter: moves it to another folder in the service (e-Boks or Digital
  Post) and moves its local files to the matching directory, so both sides
  stay alike. Read state is only changed when asked (`read: true`, when the
  owner files a letter they have read in the app); filing by rule leaves it.

  The service is changed first, and only if the letter is still where the
  archive says it is; a letter that was moved elsewhere in the meantime is
  left alone and reported.
  """

  alias Ebox.{Archive, DigitalPost, Eboks, Letter}
  alias Ebox.Eboks.Message, as: EBMessage

  @doc """
  The folders of the letter's mailbox as `{folder_id, path}`, path being the
  list of directory names (`["Bank", "Kontoudskrift"]`).
  """
  def folders(conns, %Letter{} = letter) do
    with {:ok, folders} <- service_folders(conns, letter) do
      {:ok, for({f, path} <- Archive.folder_paths(folders), do: {f.id, path})}
    end
  end

  defp service_folders(conns, %Letter{source: "digitalpost"} = l),
    do: DigitalPost.folders(conns.digitalpost, l.mailbox_id)

  defp service_folders(conns, %Letter{} = l) do
    with {:ok, mailbox} <- eboks_mailbox(conns, l), do: Eboks.folders(conns.eboks, mailbox)
  end

  @doc """
  Makes sure the folder `names` (`["Bank", "Lån"]`, from the top of the
  letter's mailbox) exists in the service and locally, creating the parts
  that are missing. Returns its local path, which `file/4` takes.
  """
  @spec ensure_folder(map(), Letter.t(), [String.t()]) ::
          {:ok, [String.t()]} | {:error, Ebox.Error.t()}
  def ensure_folder(conns, %Letter{} = letter, names) do
    names = names |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    with :ok <- valid_names(names),
         {:ok, folders} <- service_folders(conns, letter),
         {:ok, id, folders} <- ensure(conns, letter, names, nil, folders) do
      {_, path} = Enum.find(Archive.folder_paths(folders), fn {f, _} -> f.id == id end)
      File.mkdir_p!(Path.join([system_root(letter) | path]))
      {:ok, path}
    end
  end

  defp valid_names([]), do: {:error, Ebox.Error.new(:file, "the new folder needs a name")}

  defp valid_names(names) do
    if Enum.any?(names, &(Archive.clean(&1) == "")),
      do: {:error, Ebox.Error.new(:file, "a folder name cannot be only dots or slashes")},
      else: :ok
  end

  defp ensure(_conns, _letter, [], parent, folders), do: {:ok, parent, folders}

  defp ensure(conns, letter, [name | rest], parent, folders) do
    same = &(String.downcase(Archive.clean(&1)) == String.downcase(Archive.clean(name)))

    case Enum.find(folders, &(&1.parent_id == parent and same.(&1.name || ""))) do
      %{} = existing ->
        ensure(conns, letter, rest, existing.id, folders)

      nil ->
        with {:ok, created} <- create_folder(conns, letter, name, parent),
             do: ensure(conns, letter, rest, created.id, folders ++ [created])
    end
  end

  defp create_folder(conns, %Letter{source: "digitalpost"} = l, name, parent),
    do: DigitalPost.create_folder(conns.digitalpost, l.mailbox_id, name, parent)

  defp create_folder(conns, %Letter{} = l, name, parent) do
    with {:ok, mailbox} <- eboks_mailbox(conns, l),
         do: Eboks.create_folder(conns.eboks, mailbox, name, parent)
  end

  defp system_root(%Letter{json_path: json, folder: folder}),
    do: Path.join(Enum.drop(Path.split(Path.dirname(json)), -length(folder)))

  @doc """
  Moves the letter to the folder with local path `path` in both places.
  `how` is recorded in the `.json` (`"rule"` or `"user"`). Returns the letter
  as it is afterwards.
  """
  @spec file(map(), Letter.t(), [String.t()], String.t(), keyword()) ::
          {:ok, Letter.t()} | {:error, Ebox.Error.t()}
  def file(conns, %Letter{} = letter, path, how, opts \\ []) do
    read? = opts[:read] == true

    with {:ok, folders} <- folders(conns, letter),
         {:ok, folder_id} <- target(folders, path),
         :ok <- move_remote(conns, letter, folder_id, read?) do
      {:ok, move_local(letter, path, folder_id, how, read?)}
    end
  end

  defp target(folders, path) do
    case Enum.find(folders, fn {_, p} -> p == path end) do
      {id, _} -> {:ok, id}
      nil -> {:error, Ebox.Error.new(:file, "no folder #{Enum.join(path, "/")} in this mailbox")}
    end
  end

  # Moved, and marked read with the same change when the owner filed it.
  defp move_remote(conns, %Letter{source: "digitalpost"} = l, folder_id, read?) do
    dp = conns.digitalpost

    patch =
      if read?, do: %{"folderId" => folder_id, "read" => true}, else: %{"folderId" => folder_id}

    with {:ok, current} <- DigitalPost.message(dp, l.mailbox_id, l.id),
         :ok <- still_there(current.folder_id, l),
         {:ok, _} <- DigitalPost.update(dp, l.mailbox_id, l.id, patch),
         do: :ok
  end

  defp move_remote(conns, %Letter{} = l, folder_id, read?) do
    eb = conns.eboks
    message = %EBMessage{id: l.id, folder_id: to_string(l.folder_id)}

    # Details are fetched through the folder the archive knows; if the letter
    # is no longer there, e-Boks answers 404.
    with {:ok, mailbox} <- eboks_mailbox(conns, l),
         {:ok, _} <- found(Eboks.message(eb, mailbox, message), l),
         :ok <-
           Eboks.update(
             eb,
             mailbox,
             message,
             if(read?,
               do: %{folderId: eboks_id(folder_id), unread: false},
               else: %{folderId: eboks_id(folder_id)}
             )
           ),
         do: :ok
  end

  defp still_there(folder_id, l) do
    if to_string(folder_id) == to_string(l.folder_id),
      do: :ok,
      else: {:error, moved_elsewhere(l)}
  end

  defp found({:error, %Ebox.Error{status: 404}}, l), do: {:error, moved_elsewhere(l)}
  defp found(other, _), do: other

  defp moved_elsewhere(l),
    do:
      Ebox.Error.new(
        :file,
        "\"#{l.title}\" is no longer in #{Enum.join(l.folder, "/")} in the service; " <>
          "run mix ebox.archive to catch up"
      )

  defp mark_read(message, "digitalpost"), do: Map.put(message, "read", true)
  defp mark_read(message, _), do: Map.put(message, "unread", false)

  defp eboks_id(id) do
    case Integer.parse(to_string(id)) do
      {n, ""} -> n
      _ -> id
    end
  end

  defp eboks_mailbox(conns, %Letter{mailbox_id: id}) do
    case Enum.find(Eboks.mailboxes(conns.eboks), &(to_string(&1.id) == to_string(id))) do
      nil -> {:error, Ebox.Error.new(:file, "e-Boks mailbox #{id} is not available")}
      mailbox -> {:ok, mailbox}
    end
  end

  defp move_local(%Letter{} = letter, path, folder_id, how, read?) do
    old_dir = Path.dirname(letter.json_path)
    system_root = Path.join(Enum.drop(Path.split(old_dir), -length(letter.folder)))
    new_dir = Path.join([system_root | path])
    File.mkdir_p!(new_dir)

    for f <- letter.files do
      File.rename!(Path.join(old_dir, f["name"]), Path.join(new_dir, f["name"]))
    end

    new_json = Path.join(new_dir, Path.basename(letter.json_path))
    File.rename!(letter.json_path, new_json)

    Letter.update_meta!(%{letter | json_path: new_json}, fn meta ->
      meta
      |> Map.put("folder", path)
      |> Map.put("folderId", folder_id)
      |> Map.update("message", %{}, fn m ->
        m = Map.put(m, "folderId", folder_id)
        if read?, do: mark_read(m, letter.source), else: m
      end)
      |> Map.put("filed", %{
        "from" => letter.folder,
        "how" => how,
        "at" => DateTime.utc_now() |> DateTime.to_iso8601()
      })
    end)
  end
end
