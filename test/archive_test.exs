defmodule Ebox.ArchiveTest do
  use ExUnit.Case, async: false

  alias Ebox.{Device, DigitalPost, FakeDigitalPost, FakeEboksApi}

  setup do
    Req.Test.set_req_test_to_shared()
    dir = Path.join(System.tmp_dir!(), "ebox-archive-test-#{System.unique_integer([:positive])}")
    device = %{Device.generate() | cpr: "0101901234", activated: true}
    :ok = Device.save(device, dir)

    filed = FakeDigitalPost.inbox() <> "-x"

    fake =
      FakeDigitalPost.start(
        device_id: device.id,
        messages: [
          FakeDigitalPost.message(4),
          FakeDigitalPost.message(5, folder: filed, attachment: true)
        ]
      )

    :ok = DigitalPost.save_tokens(FakeDigitalPost.tokens(0), dir)
    System.put_env("EBOX_HOME", dir)
    Mix.shell(Mix.Shell.Process)

    on_exit(fn ->
      System.delete_env("EBOX_HOME")
      Mix.shell(Mix.Shell.IO)
      File.rm_rf!(dir)
    end)

    %{fake: fake, archive: Path.join(dir, "Mail")}
  end

  defp tree(root) do
    root
    |> Path.join("**")
    |> Path.wildcard()
    |> Enum.map(&(Path.relative_to(&1, root) <> if(File.dir?(&1), do: "/", else: "")))
    |> Enum.sort()
  end

  defp lines, do: for({:mix_shell, :info, [line]} <- flush(), do: line)

  defp flush do
    receive do
      message -> [message | flush()]
    after
      0 -> []
    end
  end

  test "mirrors the app: owner / system / folders, every folder, inboxes skipped", %{
    fake: fake,
    archive: archive
  } do
    Mix.Tasks.Ebox.Archive.run([archive, "--skip-inbox"])

    eb = "Søren Ærø/Post fra virksomheder/Bank/Konto_udtog/2025-05-04 Banken A_S - "
    dp = "Søren Ærø/Post fra det offentlige/Skat_2025/2026-10-06 Skattestyrelsen - Brev 5 [msg-5]"

    assert tree(archive) == [
             "Firma ApS/",
             "Firma ApS/Post fra det offentlige/",
             "Firma ApS/Post fra det offentlige/Skat_2025/",
             "Firma ApS/Post fra virksomheder/",
             "Firma ApS/Post fra virksomheder/Diverse/",
             "Firma ApS/Post fra virksomheder/Diverse/2025-05-04 Kreditinfo A_S - Brev E4 [E4].json",
             "Firma ApS/Post fra virksomheder/Diverse/2025-05-04 Kreditinfo A_S - Brev E4 [E4].pdf",
             "Søren Ærø/",
             "Søren Ærø/Post fra det offentlige/",
             "Søren Ærø/Post fra det offentlige/Skat_2025/",
             dp <> " - bilag.pdf",
             dp <> ".json",
             dp <> ".pdf",
             "Søren Ærø/Post fra virksomheder/",
             "Søren Ærø/Post fra virksomheder/Bank/",
             "Søren Ærø/Post fra virksomheder/Bank/Konto_udtog/",
             eb <> ".._.._etc_passwd [E3].json",
             eb <> ".._.._etc_passwd [E3].pdf",
             eb <> "Brev E2 [E2] - Bilag [901].pdf",
             eb <> "Brev E2 [E2] - Bilag [902].pdf",
             eb <> "Brev E2 [E2].json",
             eb <> "Brev E2 [E2].pdf",
             "Søren Ærø/Post fra virksomheder/Slettet post/",
             "Søren Ærø/Post fra virksomheder/Tom/"
           ]

    meta = archive |> Path.join(eb <> "Brev E2 [E2].json") |> File.read!() |> JSON.decode!()

    assert %{
             "source" => "e-boks",
             "mailbox" => "Søren Ærø",
             "folder" => ["Bank", "Konto_udtog"],
             "folderId" => "21",
             "files" => [%{"size" => 40}, %{"id" => "901", "size" => 50}, %{"id" => "902"}]
           } = meta

    # E3 was unread: downloading marked it read, the archive set it back.
    assert FakeEboksApi.get_message(fake, "E3").unread == true
    assert {"own", "E3", %{"unread" => true}} in FakeEboksApi.writes(fake)
    # The inbox was left alone entirely.
    refute Enum.any?(FakeEboksApi.content_reads(fake), &match?({_, "E1", _}, &1))
    assert FakeEboksApi.get_message(fake, "E1").unread == true

    assert "Søren Ærø / Post fra virksomheder: 2 new of 2 message(s) in 4 folder(s), 1 kept unread" in lines()

    Mix.Tasks.Ebox.Archive.run([archive, "--skip-inbox"])
    assert "0 new message(s) in #{archive}" in lines()
  end

  test "the archive keeps its published contract (docs/interface-archive.md)", %{
    archive: archive
  } do
    Mix.Tasks.Ebox.Archive.run([archive])
    flush()

    letters = Path.wildcard(Path.join(archive, "*/*/**/*.json"))
    assert Enum.any?(letters, &(&1 =~ "Post fra virksomheder"))
    assert Enum.any?(letters, &(&1 =~ "Post fra det offentlige"))

    for path <- letters do
      meta = path |> File.read!() |> JSON.decode!()
      [mailbox, system | _] = Path.split(Path.relative_to(path, archive))

      assert meta["source"] in ["e-boks", "digitalpost"]

      assert system ==
               if(meta["source"] == "e-boks",
                 do: "Post fra virksomheder",
                 else: "Post fra det offentlige"
               )

      assert meta["mailbox"] == mailbox
      assert is_binary(meta["mailboxId"]) or is_integer(meta["mailboxId"])
      assert is_binary(meta["message"]["id"]) and meta["message"]["id"] != ""
      assert is_list(meta["folder"]) and Enum.all?(meta["folder"], &is_binary/1)

      assert [_ | _] = meta["files"]

      for f <- meta["files"] do
        assert is_nil(f["size"]) or is_integer(f["size"])
        assert File.regular?(Path.join(Path.dirname(path), f["name"]))
      end

      if meta["source"] == "e-boks" do
        assert Map.has_key?(meta["message"], "subject")
        assert Map.has_key?(meta["message"], "received")
        assert is_map(meta["message"]["sender"])
      else
        assert Map.has_key?(meta["message"], "label")
        assert meta["message"]["receivedDateTime"] =~ ~r/Z$/
        assert is_map(meta["message"]["sender"])
      end
    end
  end

  test "verify passes a complete archive and names what is missing or damaged", %{
    archive: archive
  } do
    Mix.Tasks.Ebox.Archive.run([archive, "--skip-inbox"])
    _ = lines()

    Mix.Tasks.Ebox.Verify.run([archive, "--skip-inbox"])
    assert Enum.all?(lines(), &(&1 =~ "0 problem(s), 0 note(s)"))

    bank = Path.join(archive, "Søren Ærø/Post fra virksomheder/Bank/Konto_udtog")
    File.rm!(Path.join(bank, "2025-05-04 Banken A_S - Brev E2 [E2] - Bilag [902].pdf"))
    File.write!(Path.join(bank, "2025-05-04 Banken A_S - Brev E2 [E2].pdf"), "%PDF-short")
    File.rm_rf!(Path.join(archive, "Søren Ærø/Post fra virksomheder/Tom"))
    File.write!(Path.join(bank, "x.pdf.part"), "")

    assert_raise Mix.Error, ~r/^4 problem/, fn ->
      Mix.Tasks.Ebox.Verify.run([archive, "--skip-inbox"])
    end

    out = lines()
    assert Enum.any?(out, &(&1 =~ "problem: missing file:" and &1 =~ "Bilag [902]"))
    assert Enum.any?(out, &(&1 =~ "problem: size 10, the service says 40"))
    assert Enum.any?(out, &(&1 =~ "problem: folder missing: Søren Ærø/Post fra virksomheder/Tom"))
    assert Enum.any?(out, &(&1 =~ "problem: unfinished download"))
  end

  test "without --skip-inbox the inbox is archived and unread mail stays unread", %{
    fake: fake,
    archive: archive
  } do
    Mix.Tasks.Ebox.Archive.run([archive])

    assert File.exists?(
             Path.join(
               archive,
               "Søren Ærø/Post fra virksomheder/Indbakke/2025-05-04 Banken A_S - Brev E1 [E1].pdf"
             )
           )

    assert FakeEboksApi.get_message(fake, "E1").unread == true
    assert {"own", "E1", %{"unread" => true}} in FakeEboksApi.writes(fake)
  end

  test "a run that died before putting a letter back to unread is healed by the next", %{
    fake: fake,
    archive: archive
  } do
    # E2 is listed as read, as it would be after an interrupted download; the
    # marker left by that run says it was unread before.
    conns = Ebox.CLI.connect_sources!()
    parts = Ebox.CLI.ok!(Ebox.Archive.plan(conns, archive, skip_inbox: true))
    entry = parts |> Enum.flat_map(& &1.entries) |> Enum.find(&(&1.message.id == "E2"))
    refute entry.message.unread
    marker = Ebox.Archive.unread_marker(entry)
    File.mkdir_p!(Path.dirname(marker))
    File.write!(marker, "")

    Mix.Tasks.Ebox.Archive.run([archive, "--skip-inbox"])

    assert {"own", "E2", %{"unread" => true}} in FakeEboksApi.writes(fake)
    refute File.exists?(marker)
  end

  test "a Digital Post file the service has lost is noted, and the rest is archived", %{
    archive: archive
  } do
    device = %{Device.generate() | cpr: "0101901234", activated: true}
    :ok = Device.save(device, System.get_env("EBOX_HOME"))

    FakeDigitalPost.start(
      device_id: device.id,
      messages: [FakeDigitalPost.message(4), FakeDigitalPost.message(5)],
      gone: ["msg-4"]
    )

    Mix.Tasks.Ebox.Archive.run([archive, "--only", "digitalpost"])
    _ = lines()

    metas =
      archive |> Path.join("**/*.json") |> Path.wildcard() |> Enum.map(&JSON.decode!(File.read!(&1)))

    assert length(metas) == 2
    lost = Enum.find(metas, &(&1["message"]["id"] == "msg-4"))
    kept = Enum.find(metas, &(&1["message"]["id"] == "msg-5"))
    assert Enum.all?(lost["files"], & &1["unavailable"])
    refute Enum.any?(kept["files"], & &1["unavailable"])

    Mix.Tasks.Ebox.Verify.run([archive, "--only", "digitalpost"])
    assert Enum.any?(lines(), &(&1 =~ "0 problem(s)" and &1 =~ "note"))
  end

  describe "e-Boks token refusals" do
    setup do
      dir = Path.join(System.tmp_dir!(), "ebox-refuse-test-#{System.unique_integer([:positive])}")
      device = %{Device.generate() | cpr: "0101901234", activated: true}
      :ok = Device.save(device, dir)
      :ok = DigitalPost.save_tokens(FakeDigitalPost.tokens(0), dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir, device: device}
    end

    test "a brief failed.checkusertoken is waited out", %{dir: dir, device: device} do
      FakeDigitalPost.start(device_id: device.id, token_refusals: 2)
      assert {:ok, eb} = Ebox.Eboks.connect(dir: dir)
      assert [%{own: true} | _] = Ebox.Eboks.mailboxes(eb)
    end

    test "a lasting refusal is reported, after a bounded number of tries", %{dir: dir, device: device} do
      FakeDigitalPost.start(device_id: device.id, token_refusals: 10)
      assert {:error, %Ebox.Error{step: :eboks_token, status: 400}} = Ebox.Eboks.connect(dir: dir)
    end
  end
end
