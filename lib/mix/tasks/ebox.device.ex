defmodule Mix.Tasks.Ebox.Device do
  @shortdoc "Registers this machine on e-Boks from the stored MitID login (no MitID)"

  @moduledoc """
  Finishes or repeats the e-Boks half of activation: checks the mobile-access
  password (e-boks.dk, *Menu → Mobiladgang*) and registers this machine's key.

      mix ebox.device

  It uses the Digital Post login that `mix ebox.auth` stored, so MitID is not
  needed. Leave the password empty to skip. The password is sent once per run
  and is never stored; do not run this repeatedly with guesses.
  """

  use Mix.Task

  alias Ebox.{Auth, CLI, Device, DigitalPost}

  @impl true
  def run(_args) do
    CLI.start()

    device =
      case Device.load() do
        {:ok, device} -> device
        _ -> Mix.raise("no device yet; run mix ebox.auth first")
      end

    register(device)
  end

  @doc false
  def register(%Device{} = device) do
    case CLI.password_or_skip() do
      :skip ->
        Mix.shell().info("e-Boks skipped. Run mix ebox.device when you have the password.")

      password ->
        dp = CLI.ok!(DigitalPost.connect())
        token = CLI.ok!(DigitalPost.access_token(dp))

        case Auth.register_device(token, device, password) do
          {:ok, device} ->
            Device.save(device)
            Mix.shell().info("Device #{device.id} registered for #{device.name || "your account"}.")
            check()

          {:error, error} ->
            Mix.raise("""
            e-Boks registration did not finish: #{Exception.message(error)}
            The MitID login is kept. When ready, run: mix ebox.device (no MitID).
            After a timeout, wait a few minutes before trying again.
            """)
        end
    end
  end

  defp check do
    case Ebox.Eboks.connect() do
      {:ok, eb} ->
        names = Enum.map_join(Ebox.Eboks.mailboxes(eb), ", ", & &1.name)
        Mix.shell().info("Login works. e-Boks mailboxes: #{names}. Next: mix ebox.archive DIR")

      {:error, error} ->
        Mix.raise("Device was registered, but the test login failed: " <> Exception.message(error))
    end
  end
end
