defmodule SmppSimulatorTest do
  use ExUnit.Case
  doctest SmppSimulator

  test "greets the world" do
    assert SmppSimulator.hello() == :world
  end
end
