# config/config.exs
import Config

config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:module, :function]

config :smpp_simulator, SmppSimulator.TrafficGenerator,
  ports: [2775, 2776],
  host: {127, 0, 0, 1},
  system_id: "simulator",
  password: "password",
  retry_interval: 5000,
  max_retries: 3

config :smpp_simulator, SmppSimulator.Server,
  default_system_id: "simulator",
  default_password: "password",
  port_range: 2775..2780
