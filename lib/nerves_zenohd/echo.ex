defmodule NervesZenohd.Echo do
  @moduledoc """
  `echo/cores3/*` への問い合わせ（get）に、送られてきたペイロードを
  そのまま返す queryable。

  M5Stack CoreS3（zenohex_coreS3_check）が、タッチやボタンのデータを
  zenohd 経由で往復させ、戻ってきたデータで画面を描くために使う。
  AtomVM 版の zenohex_pico には subscriber がないので、put の折り返しでは
  なく get の返事で戻す。キーもペイロードもエンコーディングも変えない。

  同じ RPi で動いている zenohd に client としてつなぐ。zenohd がまだ
  起動していなければ、`@retry_ms` ごとにやり直す。
  """

  use GenServer
  require Logger

  @router "tcp/127.0.0.1:7447"
  @key "echo/cores3/*"
  @retry_ms 3_000

  def start_link(arg), do: GenServer.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    send(self(), :connect)
    {:ok, %{session: nil, queryable: nil}}
  end

  @impl true
  def handle_info(:connect, state) do
    config =
      Zenohex.Config.default()
      |> Zenohex.Config.update_in(["mode"], fn _ -> "client" end)
      |> Zenohex.Config.update_in(["connect", "endpoints"], fn _ -> [@router] end)

    with {:ok, session} <- Zenohex.Session.open(config),
         {:ok, queryable} <- Zenohex.Session.declare_queryable(session, @key, self()) do
      Logger.info("Echo: answering #{@key}")
      {:noreply, %{state | session: session, queryable: queryable}}
    else
      error ->
        Logger.warning("Echo: cannot connect to #{@router} (#{inspect(error)}), retrying")
        Process.send_after(self(), :connect, @retry_ms)
        {:noreply, state}
    end
  end

  def handle_info(%Zenohex.Query{} = query, state) do
    opts = [final?: true] ++ if(query.encoding, do: [encoding: query.encoding], else: [])

    case Zenohex.Query.reply(query.zenoh_query, query.key_expr, query.payload || "", opts) do
      :ok -> :ok
      error -> Logger.warning("Echo: reply failed: #{inspect(error)}")
    end

    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}
end
