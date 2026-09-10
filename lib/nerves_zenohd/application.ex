defmodule NervesZenohd.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application
  require Logger

  # Populated per-target by the rootfs_overlay-#{Mix.target()} overlay
  # (see mix.exs). Boards without a matching zenohd/chronyd build simply
  # won't have the file, and that daemon is skipped rather than crash-looping.
  @target Mix.target()
  @zenohd_bin "/usr/bin/zenohd"
  @zenohd_config "/etc/zenoh/config.json5"
  @chronyd_bin "/usr/sbin/chronyd"
  @chronyd_config "/etc/chrony.conf"
  @chronyd_rundir "/run/chrony"

  @impl true
  def start(_type, _args) do
    # chrony first, so the clock is being disciplined before zenohd starts.
    children = chronyd_children() ++ zenohd_children() ++ target_children()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: NervesZenohd.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp chronyd_children() do
    cond do
      @target == :host ->
        []

      File.exists?(@chronyd_bin) ->
        # chrony's Unix command socket and pidfile live under /run/chrony,
        # which is tmpfs and empty on every boot. Non-bang on purpose: a
        # failed mkdir must not crash-loop the app — chronyd still runs, only
        # `chronyc` would be unavailable.
        _ = File.mkdir_p(@chronyd_rundir)

        [
          Supervisor.child_spec(
            {MuonTrap.Daemon,
             [
               @chronyd_bin,
               ["-d", "-f", @chronyd_config],
               [name: :chronyd_daemon, log_output: :info, log_prefix: "chronyd: "]
             ]},
            id: :chronyd_daemon
          )
        ]

      true ->
        Logger.warning(
          "#{@chronyd_bin} not found for target #{@target}; skipping chronyd startup"
        )

        []
    end
  end

  defp zenohd_children() do
    cond do
      @target == :host ->
        []

      File.exists?(@zenohd_bin) ->
        [
          Supervisor.child_spec(
            {MuonTrap.Daemon,
             [
               @zenohd_bin,
               ["--config", @zenohd_config],
               # Route zenohd's stderr into RingLogger. Add
               # env: [{"RUST_LOG", "zenoh=info"}] here temporarily to see
               # plugin-load / storage lines during bring-up.
               [name: :zenohd_daemon, log_output: :info, log_prefix: "zenohd: "]
             ]},
            id: :zenohd_daemon
          )
        ]

      true ->
        Logger.warning(
          "#{@zenohd_bin} not found for target #{@target}; skipping zenohd startup"
        )

        []
    end
  end

  # List all child processes to be supervised
  if Mix.target() == :host do
    defp target_children() do
      [
        # Children that only run on the host during development or test.
        # In general, prefer using `config/host.exs` for differences.
        #
        # Starts a worker by calling: Host.Worker.start_link(arg)
        # {Host.Worker, arg},
      ]
    end
  else
    defp target_children() do
      [
        # Children for all targets except host
        # Starts a worker by calling: Target.Worker.start_link(arg)
        # {Target.Worker, arg},
      ]
    end
  end
end
