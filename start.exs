# start.exs
Mix.install([
  {:smppex, "~> 2.0"}
])

Application.ensure_all_started(:smpp_simulator)

# Keep the application running
Process.sleep(:infinity)
