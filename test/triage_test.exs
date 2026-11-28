defmodule Ebox.TriageTest do
  use ExUnit.Case, async: false

  alias Ebox.{
    Device,
    DigitalPost,
    Evaluate,
    FakeDigitalPost,
    FakeEboksApi,
    Filing,
    Letter,
    Reminders,
    Rules,
    Triage
  }

  setup do
    Req.Test.set_req_test_to_shared()
    dir = Path.join(System.tmp_dir!(), "ebox-triage-test-#{System.unique_integer([:positive])}")
    device = %{Device.generate() | cpr: "0101901234", activated: true}
    :ok = Device.save(device, dir)
    filed = FakeDigitalPost.inbox() <> "-x"

    statements =
      for {id, day} <- [{"S1", "01"}, {"S2", "02"}, {"S3", "03"}],
          do:
            FakeEboksApi.message(id,
              folder: 21,
              subject: "Kontoudskrift nr. #{day}  for juni",
              received: "2025-06-#{day}T10:00:00"
            )

    fake =
      FakeDigitalPost.start(
        device_id: device.id,
        messages: [
          FakeDigitalPost.message(4, reply_by: "2026-11-20T00:00:00Z"),
          FakeDigitalPost.message(5, folder: filed)
        ],
        eboks_messages:
          statements ++
            [
              FakeEboksApi.message("N1", subject: "Kontoudskrift nr. 9 for maj", unread: true),
              FakeEboksApi.message("N2", subject: "Personligt brev")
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

    archive = Path.join(dir, "Mail")
    Mix.Tasks.Ebox.Archive.run([archive])
    {:ok, dp} = DigitalPost.connect()
    {:ok, eb} = Ebox.Eboks.connect(digitalpost: dp)
    %{fake: fake, archive: archive, conns: %{digitalpost: dp, eboks: eb}}
  end

  defp letter(archive, id), do: Enum.find(Letter.all(archive), &(&1.id == id))

  test "subjects are normalised: numbers, month names and spacing" do
    assert Rules.pattern("Kontoudskrift nr. 5  for Juni 2025") == "kontoudskrift nr # for #"
    assert Rules.pattern("Lønseddel - August 2024") == "lønseddel #"
  end

  test "rules are learned from filed letters and pick out routine inbox mail", %{
    archive: archive
  } do
    Mix.Tasks.Ebox.Rules.run([archive])

    assert [%{"sender" => "Banken A/S", "subject" => "kontoudskrift nr # for #"} = rule] =
             Rules.load(archive)

    assert rule["folder"] == ["Bank", "Konto_udtog"]

    # A learned rule knows the folder, but the letter is only routine once
    # Claude found nothing to do in it.
    o = Triage.overview(archive)
    assert o.routine == []
    assert o.judge |> Enum.map(& &1.id) |> Enum.sort() == ["N1", "N2", "msg-4"]
    n1 = letter(archive, "N1")
    assert Triage.suggested_folder(o, n1) == ["Bank", "Konto_udtog"]

    nothing = fn _ ->
      {:ok, ~s({"summary": "S", "important": false, "respondBy": null, "action": null})}
    end

    {:ok, _} = Evaluate.evaluate(n1, [], runner: nothing)
    assert [{%Letter{id: "N1"}, _}] = Triage.overview(archive).routine

    # The same letter with something to do is for the user to judge.
    pay = fn _ -> {:ok, ~s({"summary": "S", "important": true, "action": "Pay"})} end
    {:ok, _} = Evaluate.evaluate(letter(archive, "N1"), [], runner: pay)
    assert Triage.overview(archive).routine == []

    # A rule the user made files without asking.
    Rules.add(archive, letter(archive, "N2"), ["Tom"])
    o = Triage.overview(archive)
    assert [{%Letter{id: "N2"}, %{"origin" => "user"}}] = o.routine
    assert o.unevaluated == 1
  end

  test "filing moves the letter in e-Boks and locally, and leaves read state", %{
    fake: fake,
    archive: archive,
    conns: conns
  } do
    n1 = letter(archive, "N1")
    assert {:ok, filed} = Filing.file(conns, n1, ["Bank", "Konto_udtog"], "rule")

    assert {"own", "N1", %{"folderId" => 21}} in FakeEboksApi.writes(fake)
    assert FakeEboksApi.get_message(fake, "N1").unread == true
    assert filed.folder == ["Bank", "Konto_udtog"]
    assert filed.json_path =~ "/Post fra virksomheder/Bank/Konto_udtog/"
    assert Enum.all?(Letter.file_paths(filed), &File.exists?/1)
    refute File.exists?(n1.json_path)
    assert filed.meta["filed"]["from"] == ["Indbakke"]

    # The archive agrees with the service afterwards.
    Mix.Tasks.Ebox.Verify.run([archive])

    assert Enum.all?(
             for({:mix_shell, :info, [l]} <- flush(), do: l),
             &(&1 =~ "0 problem(s)" or not (&1 =~ "problem"))
           )

    # Filing it again from the stale copy is refused: it is no longer there.
    assert {:error, %Ebox.Error{message: msg}} =
             Filing.file(conns, n1, ["Tom"], "user")

    assert msg =~ "no longer in Indbakke"
  end

  test "filing moves the letter in Digital Post with its version", %{
    fake: fake,
    archive: archive,
    conns: conns
  } do
    m4 = letter(archive, "msg-4")
    assert {:ok, filed} = Filing.file(conns, m4, ["Skat_2025"], "user")

    moved = Enum.find(FakeDigitalPost.get(fake, :messages), &(&1.id == "msg-4"))
    assert moved.folderId == FakeDigitalPost.inbox() <> "-x"
    assert moved.version == 2
    assert moved.read == false
    assert filed.json_path =~ "/Post fra det offentlige/Skat_2025/"
    assert filed.folder_id == FakeDigitalPost.inbox() <> "-x"
  end

  test "a new folder is made in the service and locally, reusing what exists", %{
    fake: fake,
    archive: archive,
    conns: conns
  } do
    n1 = letter(archive, "N1")

    # "Bank" exists (id 20): only "Lån" is made, under it.
    assert {:ok, ["Bank", "Lån"]} = Filing.ensure_folder(conns, n1, [" Bank ", "Lån", ""])
    assert [{"own", %{id: 900, name: "Lån", parent: %{id: 20}}}] = FakeEboksApi.new_folders(fake)
    assert File.dir?(Path.join([Path.dirname(Path.dirname(n1.json_path)), "Bank", "Lån"]))

    # Asking again makes nothing new, whatever the case.
    assert {:ok, ["Bank", "Lån"]} = Filing.ensure_folder(conns, n1, ["bank", "lån"])
    assert length(FakeEboksApi.new_folders(fake)) == 1

    assert {:ok, filed} = Filing.file(conns, n1, ["Bank", "Lån"], "user")
    assert {"own", "N1", %{"folderId" => 900}} in FakeEboksApi.writes(fake)
    assert filed.json_path =~ "/Post fra virksomheder/Bank/Lån/"

    # Digital Post, at the top of the mailbox.
    m4 = letter(archive, "msg-4")
    assert {:ok, ["Pension"]} = Filing.ensure_folder(conns, m4, ["Pension"])

    assert [%{name: "Pension", parentFolderId: nil, mailboxId: mailbox}] =
             FakeDigitalPost.get(fake, :folders)

    assert mailbox == m4.mailbox_id

    assert {:ok, %{folder: ["Pension"], read: true}} =
             Filing.file(conns, m4, ["Pension"], "user", read: true)

    assert %{read: true, folderId: "new-0"} =
             Enum.find(FakeDigitalPost.get(fake, :messages), &(&1.id == "msg-4"))

    assert {:error, %Ebox.Error{}} = Filing.ensure_folder(conns, m4, [" ", ""])
    assert {:error, %Ebox.Error{}} = Filing.ensure_folder(conns, m4, [".."])
  end

  test "the letter page offers a new folder, with Claude's suggestion filled in", %{
    fake: fake,
    archive: archive
  } do
    :persistent_term.put(Ebox.Web, %{archive: archive, port: 4100, secret: "s3cret"})
    {:ok, _} = start_supervised(%{id: :jobs, start: {Ebox.Web.Jobs, :start_link, []}})
    {:ok, _} = start_supervised(%{id: :conns, start: {Ebox.Web.Conns, :start_link, []}})

    n2 =
      Letter.update_meta!(letter(archive, "N2"), fn m ->
        Map.put(m, "evaluation", %{"summary" => "S", "folder" => ["Forsikring", "Bil"]})
      end)

    body =
      Plug.Test.conn(:get, "http://127.0.0.1/letter/#{n2.key}?pane=1")
      |> Ebox.Web.call([])
      |> Map.fetch!(:resp_body)

    assert body =~ ~s(<option value="__new__" selected>New folder…</option>)
    assert body =~ ~s(name="new_folder" value="Forsikring/Bil")

    conn =
      Plug.Test.conn(
        :post,
        "http://127.0.0.1/letter/#{n2.key}/file",
        "t=s3cret&folder=__new__&new_folder=Forsikring%2FBil"
      )
      |> form()
      |> Plug.Conn.put_req_header("accept", "application/json")
      |> Ebox.Web.call([])

    assert %{"ok" => true, "gone" => true, "msg" => msg} = JSON.decode!(conn.resp_body)
    assert msg =~ "Forsikring/Bil"

    assert [{"own", %{name: "Forsikring"}}, {"own", %{name: "Bil", parent: %{id: 900}}}] =
             FakeEboksApi.new_folders(fake)

    assert %{folder: ["Forsikring", "Bil"], read: true} = letter(archive, "N2")

    # Filed by the owner in the app: read, in the same change as the move.
    assert {"own", "N2", %{"folderId" => 901, "unread" => false}} in FakeEboksApi.writes(fake)
  end

  test "unknown folder is refused before anything is changed", %{archive: archive, conns: conns} do
    assert {:error, %Ebox.Error{message: "no folder Nope in this mailbox"}} =
             Filing.file(conns, letter(archive, "N2"), ["Nope"], "user")
  end

  test "evaluation is stored and gives the priority", %{archive: archive} do
    n2 = letter(archive, "N2")

    runner = fn prompt ->
      assert prompt =~ "Title: Personligt brev"
      assert prompt =~ "- Bank/Konto_udtog"
      refute prompt =~ "- Indbakke"

      {:ok,
       ~s(Here you go:\n{"summary": "S", "important": true, "importance": "money", "respondBy": "2026-11-20", "respondByBasis": "payment due", "action": "Pay", "folder": ["Bank"], "recurring": false, "extra": 1})}
    end

    assert {:ok, l} = Evaluate.evaluate(n2, Triage.local_folders(n2), runner: runner)
    assert %{"important" => true, "action" => "Pay", "model" => _} = Letter.evaluation(l)
    refute Map.has_key?(Letter.evaluation(l), "extra")

    assert Evaluate.priority(l, ~D[2026-11-15]) == 1
    assert Evaluate.priority(l, ~D[2026-10-01]) == 2
    assert Evaluate.priority(l, ~D[2026-12-15]) == 1
    assert Evaluate.priority(l, ~D[2027-01-15]) == 2

    # Digital Post's own reply deadline counts without any evaluation.
    m4 = letter(archive, "msg-4")
    assert Evaluate.respond_by(m4) == ~D[2026-11-20]
    assert Evaluate.priority(m4, ~D[2026-11-15]) == 3

    assert {:error, %Ebox.Error{step: :evaluate}} =
             Evaluate.evaluate(n2, [], runner: fn _ -> {:ok, "no idea"} end)
  end

  test "a reminder takes the action, the respond-by date and a link", %{archive: archive} do
    n2 = letter(archive, "N2")

    {:ok, n2} =
      Evaluate.evaluate(n2, [],
        runner: fn _ ->
          {:ok,
           ~s({"summary": "S", "important": true, "respondBy": "2026-12-01", "action": "Pay the bill"})}
        end
      )

    me = self()

    run = fn args ->
      send(me, {:osascript, args})
      :ok
    end

    assert {:ok, l} = Reminders.add(n2, "http://127.0.0.1:4100/#l-x", runner: run)
    assert_received {:osascript, ["Post", "Pay the bill", body, "2026", "12", "1"]}
    assert body =~ "Banken A/S: Personligt brev"
    assert body =~ "http://127.0.0.1:4100/#l-x"
    assert l.meta["reminder"]["due"] == "2026-12-01"
  end

  test "the web app shows the inbox by priority and refuses changes without its secret", %{
    archive: archive
  } do
    :persistent_term.put(Ebox.Web, %{archive: archive, port: 4100, secret: "s3cret"})
    {:ok, _} = start_supervised(%{id: :jobs, start: {Ebox.Web.Jobs, :start_link, []}})

    conn = Plug.Test.conn(:get, "http://127.0.0.1/") |> Ebox.Web.call([])
    assert conn.status == 200
    assert conn.resp_body =~ "Personligt brev"
    assert conn.resp_body =~ ~s(<script src="/app.js")

    conn = Plug.Test.conn(:get, "http://evil.example/") |> Ebox.Web.call([])
    assert conn.status == 403

    key = letter(archive, "N2").key

    conn =
      Plug.Test.conn(:post, "http://127.0.0.1/letter/#{key}/reminder", "t=wrong")
      |> form()
      |> Ebox.Web.call([])

    assert conn.status == 403

    # The page's script asks for JSON instead of a redirect.
    conn =
      Plug.Test.conn(:post, "http://127.0.0.1/letter/nope/file", "t=s3cret&folder=Nope")
      |> form()
      |> Plug.Conn.put_req_header("accept", "application/json")
      |> Ebox.Web.call([])

    assert %{"ok" => false, "gone" => false, "msg" => _} = JSON.decode!(conn.resp_body)

    conn = Plug.Test.conn(:get, "http://127.0.0.1/letter/#{key}/file/0") |> Ebox.Web.call([])
    assert conn.status == 200
    assert conn.resp_body =~ "%PDF"

    assert Plug.Test.conn(:get, "http://127.0.0.1/letter/#{key}/file/5")
           |> Ebox.Web.call([])
           |> Map.get(:status) == 404
  end

  test "a letter's page shows its files; HTML from a letter runs sandboxed", %{archive: archive} do
    :persistent_term.put(Ebox.Web, %{archive: archive, port: 4100, secret: "s3cret"})
    {:ok, _} = start_supervised(%{id: :jobs, start: {Ebox.Web.Jobs, :start_link, []}})
    l = letter(archive, "N2")

    # A letter with an HTML attachment that tries to run a script.
    html = Path.join(Path.dirname(l.json_path), "x [N2] - Bilag.html")
    File.write!(html, "<script>fetch('/')</script><p>Hej</p>")

    Letter.update_meta!(l, fn meta ->
      Map.update!(meta, "files", &(&1 ++ [%{"name" => Path.basename(html), "size" => 40}]))
    end)

    get = fn path -> Plug.Test.conn(:get, "http://127.0.0.1" <> path) |> Ebox.Web.call([]) end

    conn = get.("/letter/#{l.key}")
    assert conn.status == 200
    assert conn.resp_body =~ "Personligt brev"

    assert conn.resp_body =~
             ~s(<iframe class="viewer" src="/letter/#{l.key}/file/0#view=FitH&navpanes=0")

    assert conn.resp_body =~ "Bilag"
    assert conn.resp_body =~ ~s(name="from" value="letter")
    assert conn.resp_body =~ ~s(<nav id="list")

    # Only the pane, for the page's script.
    n = length(l.files)
    conn = get.("/letter/#{l.key}?f=#{n}&pane=1")
    assert conn.resp_body =~ ~s(src="/letter/#{l.key}/file/#{n}" sandbox)
    refute conn.resp_body =~ ~s(<nav id="list")

    assert get.("/app.js").resp_body =~ "addEventListener"

    conn = get.("/letter/#{l.key}/file/#{n}")
    assert conn.resp_body =~ "<p>Hej</p>"
    [csp] = Plug.Conn.get_resp_header(conn, "content-security-policy")
    assert csp =~ "sandbox"
    assert csp =~ "default-src 'none'"

    conn = get.("/letter/#{l.key}/file/0?download=1")
    assert [disp] = Plug.Conn.get_resp_header(conn, "content-disposition")
    assert disp =~ "attachment"
    assert Plug.Conn.get_resp_header(conn, "content-security-policy") == []

    assert get.("/letter/nope").status == 404
  end

  test "attention: the last 60 days until filed, near deadlines, and 5 to clean up", %{
    archive: archive
  } do
    alias Ebox.Attention
    today = ~D[2026-11-25]

    set = fn id, received, eval ->
      Letter.update_meta!(letter(archive, id), fn m ->
        m |> put_in(["message", "received"], received) |> Map.put("evaluation", eval)
      end)
    end

    why = fn day -> for {l, why, _} <- Attention.list(archive, day), do: {l.id, why} end

    # A recent letter stays, also with a deadline long past or nothing to do.
    set.("N1", "2026-11-01T10:00:00", nil)
    set.("N2", "2026-10-01T10:00:00", %{"important" => true, "respondBy" => "2026-10-02"})
    list = why.(today)
    assert {"N1", "Nyt brev"} in list
    assert {"N2", "Svarfrist var 2/10"} in list
    assert {"msg-4", "Svarfrist var 20/11"} in list

    # At 61 days an important letter goes to the clean-up.
    assert {"N2", "Oprydning, 1 tilbage"} in why.(~D[2026-12-01])

    # Clean-up: always the same number, newest first.
    set.("N1", "2025-01-01T10:00:00", %{"important" => true})

    assert [{"msg-4", _}, {"N2", "Oprydning, 2 tilbage"}, {"N1", "Oprydning, 2 tilbage"}] =
             why.(~D[2026-12-01])

    File.mkdir_p!(Path.dirname(Attention.path(archive)))
    File.write!(Attention.path(archive), JSON.encode!(%{"cleanup" => 1}))
    assert [{"msg-4", _}, {"N2", "Oprydning, 2 tilbage"}] = why.(~D[2026-12-01])
  end

  test "a host finds Ebox in :pg, draws its letters and their documents, and files them", %{
    archive: archive,
    conns: conns,
    fake: fake
  } do
    url = fn key -> "http://127.0.0.1:4100/letter/#{key}" end
    home = "http://127.0.0.1:4100/"

    pid =
      start_supervised!(
        {Ebox.Web.Host, archive: archive, url: url, home: home, conns: fn -> {:ok, conns} end}
      )

    assert pid in :pg.get_members(:mu, {:mu_system, "ebox"})
    call = &GenServer.call(pid, {:mu, 2, &1})

    assert {:ok, %{"kinds" => ["message"], "messages" => [], "home" => ^home} = d} =
             call.(:describe)

    assert d["views"] == ["chip", "card", "page"]
    assert %{"page" => 1, "documents" => 1, "observable" => 1, "styled" => 1} = d["protocols"]

    # Its own stylesheet: only its own names, nothing fetched or fixed.
    assert {:ok, css} = call.(:style)
    assert css =~ ".ebox-letter"
    refute css =~ ~r/@import|@scope|url\(|position\s*:\s*fixed|\\/i

    for [class] <- Regex.scan(~r/\.(-?[a-z][\w-]*)/, css), do: assert(class =~ ~r/^ebox-/)
    assert {:error, :unsupported} = GenServer.call(pid, {:mu, 1, :describe})

    # A subject that is markup stays text.
    n2 =
      Letter.update_meta!(letter(archive, "N2"), fn meta ->
        meta
        |> put_in(["message", "subject"], "Brev <script>x</script> & svar")
        |> Map.put("evaluation", %{
          "important" => true,
          "summary" => "Om <b>noget</b>",
          "folder" => ["Forsikring", "Bil"],
          "respondBy" => Date.to_iso8601(Date.add(Date.utc_today(), 5))
        })
      end)

    ref = Ebox.Web.Host.ref(n2)
    assert ref == "ebox:message:e-boks/own/N2"

    {:ok, chip} = call.({:render, ref, "chip", %{}})
    {:ok, card} = call.({:render, ref, "card", %{}})
    {:ok, page} = call.({:render, ref, "page", %{}})

    for html <- [chip, card, page] do
      assert html =~ "Brev &lt;script&gt;x&lt;/script&gt; &amp; svar"
      refute html =~ ~r/<script|<style|<iframe|style=|\son\w+=|\saction=/
    end

    assert card =~ "mu-status--bad"
    assert page =~ "Om &lt;b&gt;noget&lt;/b&gt;"
    assert page =~ ~s(<div data-mu-doc="0"></div>)
    assert page =~ ~s(<form class="ebox-file" data-mu-send="arkiver">)
    assert page =~ ~s(<option value="__new__" selected>)
    assert page =~ ~s(name="new_folder" value="Forsikring/Bil")
    assert {:ok, ^page} = call.({:render, ref, "page", %{"fil" => "99"}})
    assert {:error, :unknown_view} = call.({:render, ref, "nope", %{}})

    # The document, as Ebox's own app serves it.
    assert {:ok, %{"type" => type, "name" => _, "data" => data}} = call.({:fetch, ref, 0})
    assert is_binary(type) and byte_size(data) > 0
    assert data == File.read!(hd(Letter.file_paths(n2)))
    assert {:error, :unknown_document} = call.({:fetch, ref, 99})

    # Filed elsewhere right after: still found, at once.
    moved_dir = Path.join(Path.dirname(Path.dirname(n2.json_path)), "Bank")
    moved = Path.join(moved_dir, Path.basename(n2.json_path))
    File.rename!(n2.json_path, moved)
    assert {:ok, ^card} = call.({:render, ref, "card", %{}})
    File.rename!(moved, n2.json_path)
    assert {:ok, "http://127.0.0.1:4100/letter/" <> key} = call.({:locate, ref})
    assert key == n2.key

    assert {:ok, items} = call.({:query, "attention", %{}})
    item = Enum.find(items, &(&1["ref"] == ref))
    assert %{"why" => "Svarfrist " <> _, "due" => due, "status" => "bad"} = item
    assert item["title"] == n2.title and item["date"] == Date.to_iso8601(n2.received_at)
    assert due == Date.to_iso8601(Date.add(Date.utc_today(), 5))
    refute Enum.any?(items, &(&1["ref"] =~ "/S1"))

    assert {:ok, [%{"ref" => ^ref}]} = call.({:query, "search", %{"q" => "SVAR banken"}})
    assert {:ok, all} = call.({:query, "search", %{"q" => ""}})
    assert ref in Enum.map(all, & &1["ref"])
    assert {:error, :unknown_query} = call.({:query, "nope", %{}})

    for bad <- ["ebox:message:skal-check-findes-ikke", "ebox:message:e-boks/own/nope", "x"] do
      assert {:error, :unknown_ref} = call.({:render, bad, "card", %{}})
      assert {:error, :unknown_ref} = call.({:fetch, bad, 0})
      assert {:error, :unknown_ref} = call.({:locate, bad})
    end

    # Filing from the page: without a folder the page comes back with the
    # error; with one the letter is filed, read, and the hosts are told.
    :ok = :pg.join(:mu, :mu_hosts, self())

    assert {:ok, {:draw, again}} = call.({:send, ref, "arkiver", %{"folder" => ""}})
    assert again =~ "mu-error"
    refute again =~ ~r/<script|<iframe/

    args = %{"folder" => "__new__", "new_folder" => "Forsikring/Bil", "rule" => ""}
    assert {:ok, {:done, %{}}} = call.({:send, ref, "arkiver", args})
    assert_receive {:mu, 2, {:changed, ^ref}}
    assert %{folder: ["Forsikring", "Bil"], read: true} = letter(archive, "N2")
    assert {"own", "N2", %{"folderId" => 901, "unread" => false}} in FakeEboksApi.writes(fake)

    {:ok, filed} = call.({:render, ref, "page", %{}})
    refute filed =~ "data-mu-send=\"arkiver\""
    assert {:error, _} = call.({:send, ref, "nope", %{}})
  end

  defp form(conn),
    do: Plug.Conn.put_req_header(conn, "content-type", "application/x-www-form-urlencoded")

  defp flush do
    receive do
      m -> [m | flush()]
    after
      0 -> []
    end
  end
end
