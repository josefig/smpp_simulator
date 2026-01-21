# lib/smpp_simulator/application.ex
defmodule SmppSimulator.Application do
  @moduledoc false
  use Application

  def start(_type, _args) do
    children = [
      Supervisor.child_spec({SmppSimulator.Server, [port: 2775, dlr_status: "DELIVRD"]}, id: :delivered),
      Supervisor.child_spec({SmppSimulator.Server, [port: 2776, dlr_status: "UNDELIV"]}, id: :undelivered),
#      SmppSimulator.TrafficGenerator
    ]

    opts = [strategy: :one_for_one, name: SmppSimulator.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
