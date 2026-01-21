# test_smppex.exs
IO.puts("Testing smppex installation...")

try do
  # Try to load smppex
  Application.ensure_all_started(:smppex)
  IO.puts("✓ smppex loaded successfully")
  
  # Try to use Smppex modules
  IO.puts("Smppex version: #{Application.spec(:smppex, :vsn)}")
  
  # List available modules
  modules = [
    Smppex,
    Smppex.Pdu,
    Smppex.Session,
    Smppex.SequenceNumber
  ]
  
  Enum.each(modules, fn module ->
    if Code.ensure_loaded?(module) do
      IO.puts("✓ #{module} is available")
    else
      IO.puts("✗ #{module} is NOT available")
    end
  end)
  
  # Try to create a simple PDU
  pdu = %Smppex.Pdu{
    command_id: :submit_sm,
    command_status: 0,
    sequence_number: 1,
    mandatory_parameters: [
      service_type: "",
      source_addr_ton: 1,
      source_addr_npi: 1,
      source_addr: "1234567890",
      dest_addr_ton: 1,
      dest_addr_npi: 1,
      destination_addr: "0987654321",
      esm_class: 0,
      protocol_id: 0,
      priority_flag: 0,
      schedule_delivery_time: "",
      validity_period: "",
      registered_delivery: 1,
      replace_if_present_flag: 0,
      data_coding: 0,
      sm_default_msg_id: 0,
      short_message: "Test"
    ]
  }
  
  IO.puts("✓ Created PDU: #{inspect(Smppex.Pdu.command_name(pdu))}")
  
catch
  error ->
    IO.puts("✗ Error: #{inspect(error)}")
    IO.puts("Trying to install smppex...")
    
    # Try to install via Mix.install
    Mix.install([{:smppex, "~> 2.0"}])
    
    IO.puts("✓ smppex installed via Mix.install")
    
    # Test again
    pdu = %Smppex.Pdu{
      command_id: :submit_sm,
      command_status: 0,
      sequence_number: 1,
      mandatory_parameters: []
    }
    
    IO.puts("✓ Created test PDU")
end
