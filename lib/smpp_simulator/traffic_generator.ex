# lib/smpp_simulator/traffic_generator.ex
defmodule SmppSimulator.TrafficGenerator do
  @moduledoc """
  Generates test SMPP traffic to both ports
  """
  use GenServer

  require Logger

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  def init(:ok) do
    # Wait a bit before starting traffic to ensure servers are up
    Process.send_after(self(), :start_traffic, 3000)
    {:ok, %{sockets: %{}}}
  end

  def handle_info(:start_traffic, state) do
    Logger.info("Starting traffic generation...")
    
    # Try to connect to both ports
    sockets =
      [2775, 2776]
      |> Enum.reduce(%{}, fn port, acc ->
        case connect_to_port(port) do
          {:ok, socket} ->
            Logger.info("Connected to port #{port}")
            Map.put(acc, port, socket)
          {:error, reason} ->
            Logger.error("Failed to connect to port #{port}: #{inspect(reason)}")
            acc
        end
      end)

    if map_size(sockets) > 0 do
      # Start sending messages
      Process.send_after(self(), :send_messages, 2000)
      {:noreply, %{state | sockets: sockets}}
    else
      Logger.error("Could not connect to any SMPP server")
      {:noreply, state}
    end
  end

  def handle_info(:send_messages, %{sockets: sockets} = state) do
    # Send a test message to each connected port
    Enum.each(sockets, fn {port, socket} ->
      send_test_message(socket, port)
    end)
    
    # Schedule next batch
    interval = :rand.uniform(10000) + 5000  # 5-15 seconds
    Process.send_after(self(), :send_messages, interval)
    
    {:noreply, state}
  end
# Add this to your TrafficGenerator module
def handle_info({:tcp, socket, data}, state) do
  Logger.info("Received #{byte_size(data)} bytes from server")
  
  # Parse the response
  case data do
    <<_len::32, cmd::32, status::32, seq::32, _rest::binary>> ->
      Logger.info("Response: cmd=0x#{Integer.to_string(cmd, 16)}, status=#{status}, seq=#{seq}")
    
    _ ->
      Logger.warning("Unparseable response received")
  end
  
  {:noreply, state}
end

def handle_info({:tcp_closed, socket}, state) do
  Logger.warning("Connection closed by server")
  
  # Try to reconnect
  if state.config[:retry_interval] do
    Process.send_after(self(), :connect, state.config[:retry_interval])
  end
  
  {:noreply, %{state | connected: false, socket: nil}}
end

def handle_info({:tcp_error, socket, reason}, state) do
  Logger.error("TCP error: #{reason}")
  {:noreply, state}
end

# In lib/smpp_simulator/traffic_generator.ex, update connect_to_port:

defp connect_to_port(port) do
  Logger.info("Attempting to connect to port #{port}...")
  
  case :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 5000) do
    {:ok, socket} ->
      Logger.info("Connected to port #{port}")
      
      # Create bind PDU
      bind_pdu = create_bind_pdu()
      
      # Send bind request
      case :gen_tcp.send(socket, bind_pdu) do
        :ok ->
          Logger.info("Bind request sent to port #{port}")
          
          # Set socket to active: once to receive the response
          :inet.setopts(socket, active: :once)
          
          # Wait for response with a receive block instead of recv
          receive do
            {:tcp, ^socket, response} ->
              Logger.info("Received #{byte_size(response)} bytes response from port #{port}")
              
              # Parse response to check if bind was successful
              case response do
                <<_len::32, 0x80000002::32, status::32, _seq::32, _rest::binary>> ->
                  if status == 0 do
                    Logger.info("✓ Bind successful on port #{port}")
                    # Keep socket in active mode for future messages
                    :inet.setopts(socket, active: true)
                    {:ok, socket}
                  else
                    Logger.error("✗ Bind failed with status: #{status}")
                    :gen_tcp.close(socket)
                    {:error, :bind_failed}
                  end
                _ ->
                  Logger.error("Unexpected response from port #{port}")
                  :gen_tcp.close(socket)
                  {:error, :invalid_response}
              end
          after
            5000 ->
              Logger.error("No response from port #{port}: timeout")
              :gen_tcp.close(socket)
              {:error, :timeout}
          end
        
        {:error, reason} ->
          Logger.error("Failed to send bind request: #{reason}")
          :gen_tcp.close(socket)
          {:error, reason}
      end
    
    {:error, reason} ->
      Logger.error("Failed to connect to port #{port}: #{inspect(reason)}")
      {:error, reason}
  end
end

defp create_bind_pdu do
  # Create a bind_transceiver PDU
  system_id = "simulator"
  password = "password"
  
  # Build the PDU
  <<
    0x00, 0x00, 0x00, 0x2F,  # Length: 47 bytes
    0x00, 0x00, 0x00, 0x02,  # Command: bind_transceiver
    0x00, 0x00, 0x00, 0x00,  # Status: ESME_ROK
    0x00, 0x00, 0x00, 0x01,  # Sequence: 1
    # System ID: "simulator" + null
    115, 105, 109, 117, 108, 97, 116, 111, 114, 0,
    # Password: "password" + null  
    112, 97, 115, 115, 119, 111, 114, 100, 0,
    # System type: "" + null
    0,
    # Interface version
    0x34,
    # Addr ton
    0x00,
    # Addr npi
    0x00,
    # Address range: "" + null
    0
  >>
end
  defp send_bind_request(socket) do
    system_id = "simulator"
    password = "password"
    
    body = <<
      system_id::binary, 0,
      password::binary, 0,
      "SMPP", 0,
      0x34,  # interface_version (SMPP 3.4)
      1,     # addr_ton
      1,     # addr_npi
      "", 0  # address_range (empty)
    >>
    
    pdu = <<
      (byte_size(body) + 16)::32-integer,
      0x00000002::32-integer,  # bind_transceiver
      0::32-integer,           # command_status
      1::32-integer,           # sequence_number
      body::binary
    >>
    
    :gen_tcp.send(socket, pdu)
  end

  defp send_test_message(socket, port) do
    source_addr = "447700900#{:rand.uniform(999)}"
    dest_addr = "447700900#{:rand.uniform(999)}"
    message = "Test message to port #{port}"
    
    body = <<
      0,  # service_type (empty)
      1,  # source_addr_ton
      1,  # source_addr_npi
      byte_size(source_addr)::8, source_addr::binary,
      1,  # dest_addr_ton
      1,  # dest_addr_npi
      byte_size(dest_addr)::8, dest_addr::binary,
      0,  # esm_class
      0,  # protocol_id
      0,  # priority_flag
      "", 0,  # schedule_delivery_time (empty)
      "", 0,  # validity_period (empty)
      1,  # registered_delivery (request DLR)
      0,  # replace_if_present_flag
      0,  # data_coding
      0,  # sm_default_msg_id
      byte_size(message)::8, message::binary
    >>
    
    pdu = <<
      (byte_size(body) + 16)::32-integer,
      0x00000004::32-integer,  # submit_sm
      0::32-integer,           # command_status
      System.unique_integer([:positive])::32-integer,
      body::binary
    >>
    
    :gen_tcp.send(socket, pdu)
    Logger.debug("Sent test message to port #{port}")
  end
end
