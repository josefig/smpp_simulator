defmodule SmppSimulator.Server do
  use GenServer
  require Logger

  # SMPP Command IDs
  @bind_transceiver 0x00000009
  @bind_transceiver_resp 0x80000009
  @bind_transmitter 0x00000002
  @bind_transmitter_resp 0x80000002
  @bind_receiver 0x00000001
  @bind_receiver_resp 0x80000001
  @submit_sm 0x00000004
  @submit_sm_resp 0x80000004
  @deliver_sm 0x00000005
  @deliver_sm_resp 0x80000005
  @enquire_link 0x00000015
  @enquire_link_resp 0x80000015
  @unbind 0x00000006
  @unbind_resp 0x80000006
  @generic_nack 0x80000000

  # Command status codes
  @esme_rok 0x00000000
  @esme_rinvcmdid 0x00000003
  @esme_rinvpaswd 0x0000000D

  def start_link(opts \\ []) do
    port = Keyword.get(opts, :port, 2775)
    name = :"smpp_server_#{port}"
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def init(opts) do
    port = Keyword.get(opts, :port, 2775)
    dlr_status = Keyword.get(opts, :dlr_status, "DELIVRD")
    
    case :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true, packet: 0]) do
      {:ok, listen_socket} ->
        Logger.info("SMPP Server started on port #{port} (DLR: #{dlr_status})")
        
        spawn_link(fn -> accept_loop(listen_socket, port, dlr_status) end)
        
        {:ok, %{port: port, listen_socket: listen_socket, dlr_status: dlr_status}}
      
      {:error, reason} ->
        Logger.error("Failed to start server on port #{port}: #{reason}")
        {:stop, reason}
    end
  end

  defp accept_loop(listen_socket, port, dlr_status) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, socket} ->
        Logger.debug("Port #{port}: New connection accepted")
        spawn_link(fn -> handle_client(socket, port, dlr_status) end)
        accept_loop(listen_socket, port, dlr_status)
      
      {:error, reason} ->
        Logger.error("Port #{port}: Accept error: #{reason}")
        Process.sleep(1000)
        accept_loop(listen_socket, port, dlr_status)
    end
  end

  defp handle_client(socket, port, dlr_status) do
    {:ok, {ip, client_port}} = :inet.peername(socket)
    client_addr = "#{:inet.ntoa(ip)}:#{client_port}"
    Logger.info("Port #{port}: Client connected: #{client_addr}")
    
    :inet.setopts(socket, [:binary, active: false])
    
    # Initialize full state with all required fields
    state = %{
      bound: false,
      system_id: nil,
      system_type: nil,
      interface_version: 0x34,  # SMPP v3.4
      addr_ton: 0,
      addr_npi: 0,
      address_range: ""
    }
    
    client_loop(socket, client_addr, port, dlr_status, state)
  end

  defp client_loop(socket, client_addr, port, dlr_status, state) do
    case :gen_tcp.recv(socket, 0, 60000) do
      {:ok, data} ->
        Logger.debug("Port #{port}: Received #{byte_size(data)} bytes from #{client_addr}")
        
        case parse_pdu_header(data) do
          {:ok, len, cmd, status, seq} ->
            Logger.debug("Port #{port}: PDU cmd=0x#{Integer.to_string(cmd, 16)}, seq=#{seq}")
            new_state = handle_pdu(cmd, seq, socket, data, client_addr, port, dlr_status, state)
            client_loop(socket, client_addr, port, dlr_status, new_state)
          
          {:error, reason} ->
            Logger.warning("Port #{port}: Invalid PDU from #{client_addr}: #{reason}")
            client_loop(socket, client_addr, port, dlr_status, state)
        end
      
      {:error, :timeout} ->
        Logger.info("Port #{port}: Client #{client_addr} timeout (60s inactivity)")
        :gen_tcp.close(socket)
      
      {:error, :closed} ->
        Logger.info("Port #{port}: Client #{client_addr} disconnected")
        :gen_tcp.close(socket)
      
      {:error, reason} ->
        Logger.error("Port #{port}: Error from #{client_addr}: #{reason}")
        :gen_tcp.close(socket)
    end
  end

  defp parse_pdu_header(<<len::32, cmd::32, status::32, seq::32, _rest::binary>>) when len >= 16 do
    {:ok, len, cmd, status, seq}
  end
  
  defp parse_pdu_header(data) when byte_size(data) < 16 do
    {:error, :pdu_too_short}
  end
  
  defp parse_pdu_header(_) do
    {:error, :invalid_pdu_format}
  end

  # Handle BIND_TRANSCEIVER (0x00000009)
  defp handle_pdu(@bind_transceiver, seq, socket, data, client_addr, port, dlr_status, state) do
    Logger.info("Port #{port}: BIND_TRANSCEIVER from #{client_addr}")
    handle_bind_request(data, seq, socket, client_addr, port, dlr_status, state)
  end

  # Handle BIND_TRANSMITTER (0x00000002) - for backward compatibility
  defp handle_pdu(@bind_transmitter, seq, socket, data, client_addr, port, dlr_status, state) do
    Logger.info("Port #{port}: BIND_TRANSMITTER from #{client_addr}")
    handle_bind_request(data, seq, socket, client_addr, port, dlr_status, state)
  end

  # Handle BIND_RECEIVER (0x00000001) - for backward compatibility
  defp handle_pdu(@bind_receiver, seq, socket, data, client_addr, port, dlr_status, state) do
    Logger.info("Port #{port}: BIND_RECEIVER from #{client_addr}")
    handle_bind_request(data, seq, socket, client_addr, port, dlr_status, state)
  end

  defp handle_pdu(@submit_sm, seq, socket, data, client_addr, port, dlr_status, state) do
    # submit_sm
    if state.bound do
      # Parse to check if DLR was requested
      case parse_submit_sm(data, port) do
        {:ok, message_id, dlr_requested} ->
          Logger.info("Port #{port}: submit_sm from #{client_addr}, DLR: #{dlr_requested}")
          
          # Send immediate response
          send_submit_sm_response(socket, seq, client_addr, port, message_id)
          
          # If DLR was requested, send it after a delay
          if dlr_requested do
            Logger.info("Port #{port}: Scheduling DLR for #{message_id}")
            
            spawn(fn ->
              Process.sleep(2000)
              send_delivery_receipt(socket, message_id, client_addr, port, dlr_status)
            end)
          end
        {:error, reason} ->
          Logger.error("Port #{port}: Failed to parse submit_sm: #{reason}")
          send_generic_nack(socket, seq, client_addr, port, @esme_rinvcmdid)
      end
    else
      send_generic_nack(socket, seq, client_addr, port, @esme_rinvpaswd)
    end
    state
  end

  defp handle_pdu(@deliver_sm_resp, seq, socket, _data, client_addr, port, _dlr_status, state) do
  Logger.info("Port #{port}: Received deliver_sm_resp from #{client_addr} for DLR")
  state  # No response needed
  end

  defp handle_pdu(@deliver_sm, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # deliver_sm (MO message from client)
    Logger.info("Port #{port}: Received deliver_sm (MO) from #{client_addr}")
    send_deliver_sm_response(socket, seq, client_addr, port)
    state
  end

  defp handle_pdu(@enquire_link, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # enquire_link
    Logger.debug("Port #{port}: enquire_link from #{client_addr}")
    send_enquire_link_response(socket, seq, client_addr, port)
    state
  end

  defp handle_pdu(@unbind, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # unbind
    Logger.info("Port #{port}: unbind from #{client_addr}")
    send_unbind_response(socket, seq, client_addr, port)
    %{state | bound: false, system_id: nil, system_type: nil}
  end

  defp handle_pdu(cmd, seq, socket, _data, client_addr, port, _dlr_status, state) do
    Logger.warning("Port #{port}: Unsupported command 0x#{Integer.to_string(cmd, 16)} from #{client_addr}")
    send_generic_nack(socket, seq, client_addr, port, @esme_rinvcmdid)
    state
  end

  # Helper function to handle all bind requests
  defp handle_bind_request(data, seq, socket, client_addr, port, dlr_status, state) do
    case parse_bind_request(data) do
      {:ok, system_id, password, system_type, interface_version, addr_ton, addr_npi, address_range} ->
        Logger.info("""
        Port #{port}: Bind attempt - 
        System ID: #{system_id}, 
        Password: #{password}, 
        System Type: #{system_type}
        """)
        
        # Check credentials
        if system_id == "simulator" and password == "password" do
          send_bind_response(socket, seq, client_addr, port, system_id)
          Logger.info("Port #{port}: Bind successful for #{system_id}")
          
          # Update state with all fields
          %{state | 
            bound: true, 
            system_id: system_id,
            system_type: system_type,
            interface_version: interface_version,
            addr_ton: addr_ton,
            addr_npi: addr_npi,
            address_range: address_range
          }
        else
          send_generic_nack(socket, seq, client_addr, port, @esme_rinvpaswd)
          Logger.warning("Port #{port}: Bind failed - invalid credentials")
          state
        end
      
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to parse bind request: #{reason}")
        send_generic_nack(socket, seq, client_addr, port, @esme_rinvcmdid)
        state
    end
  end

  defp parse_bind_request(data) do
    try do
      case data do
        <<_len::32, _cmd::32, _status::32, _seq::32, rest::binary>> ->
          # Parse system_id (c-string)
          case parse_cstring(rest) do
            {system_id, rest1} ->
              # Parse password (c-string)
              case parse_cstring(rest1) do
                {password, rest2} ->
                  # Parse system_type (c-string)
                  case parse_cstring(rest2) do
                    {system_type, rest3} ->
                      # Parse interface_version, addr_ton, addr_npi
                      <<interface_version::8, addr_ton::8, addr_npi::8, rest4::binary>> = rest3
                      
                      # Parse address_range (c-string)
                      case parse_cstring(rest4) do
                        {address_range, _} ->
                          {:ok, system_id, password, system_type, interface_version, addr_ton, addr_npi, address_range}
                        _ ->
                          {:error, :invalid_address_range}
                      end
                    _ ->
                      {:error, :invalid_system_type}
                  end
                _ ->
                  {:error, :invalid_password}
              end
            _ ->
              {:error, :invalid_system_id}
          end
        _ ->
          {:error, :invalid_format}
      end
    rescue
      e -> {:error, e}
    end
  end

  defp parse_submit_sm(data, port) do
    try do
      case data do
        <<_len::32, _cmd::32, _status::32, _seq::32, rest::binary>> ->
          # Skip service_type
          {_, rest1} = parse_cstring(rest)
          
          # Skip source_addr_ton, source_addr_npi, source_addr
          <<_source_ton::8, _source_npi::8, rest2::binary>> = rest1
          {_, rest3} = parse_cstring(rest2)
          
          # Skip dest_addr_ton, dest_addr_npi, dest_addr
          <<_dest_ton::8, _dest_npi::8, rest4::binary>> = rest3
          {_, rest5} = parse_cstring(rest4)
          
          # Parse esm_class, protocol_id, priority_flag
          <<_esm_class::8, _protocol_id::8, _priority_flag::8, rest6::binary>> = rest5
          
          # Skip schedule_delivery_time
          {_, rest7} = parse_cstring(rest6)
          
          # Skip validity_period
          {_, rest8} = parse_cstring(rest7)
          
          # Now at registered_delivery
          case rest8 do
            <<registered_delivery::8, _rest9::binary>> ->
              dlr_requested = registered_delivery in [0x01, 0x02, 0x03]
              
              # Generate message ID with port
              message_id = "ID#{port}#{System.system_time(:millisecond)}"
              
              {:ok, message_id, dlr_requested}
            _ ->
              {:error, :no_registered_delivery}
          end
        _ ->
          {:error, :invalid_format}
      end
    rescue
      e -> {:error, e}
    end
  end

  defp parse_cstring(binary) do
    case :binary.split(binary, <<0>>) do
      [part, rest] -> {part, rest}
      _ -> {"", ""}
    end
  end

  # Response sending functions

  defp send_bind_response(socket, seq, client_addr, port, system_id) do
    system_id_len = byte_size(system_id) + 1
    total_length = 16 + system_id_len
    
    response = <<
      total_length::32,
      @bind_transceiver_resp::32,
      @esme_rok::32,
      seq::32,
      system_id::binary, 0
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.info("Port #{port}: bind_transceiver_resp sent to #{client_addr}")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send bind response to #{client_addr}: #{reason}")
    end
  end

  defp send_submit_sm_response(socket, seq, client_addr, port, message_id) do
    message_id_len = byte_size(message_id) + 1
    total_length = 16 + message_id_len
    
    response = <<
      total_length::32,
      @submit_sm_resp::32,
      @esme_rok::32,
      seq::32,
      message_id::binary, 0
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.info("Port #{port}: submit_sm_resp sent to #{client_addr} (msg_id: #{message_id})")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send submit_sm response to #{client_addr}: #{reason}")
    end
  end
defp format_smpp_date(datetime) do
  # Format: YYMMDDhhmmss (e.g., "260123171923" for Jan 23, 2026, 17:19:23)
  year = rem(datetime.year, 100)  # Last 2 digits of year
  month = datetime.month
  day = datetime.day
  hour = datetime.hour
  minute = datetime.minute
  second = datetime.second
  
  :io_lib.format("~2..0B~2..0B~2..0B~2..0B~2..0B~2..0B", 
    [year, month, day, hour, minute, second])
  |> to_string()
  end

  defp send_delivery_receipt(socket, message_id, client_addr, port, dlr_status) do
  try do
    # Get current timestamp
    {{year, month, day}, {hour, minute, second}} = :calendar.universal_time()
    submit_date = :io_lib.format("~2..0B~2..0B~2..0B~2..0B~2..0B~2..0B", 
      [rem(year, 100), month, day, hour, minute, second]) |> to_string()
    
    # SMPP delivery receipt
    receipt = "id:#{message_id} sub:001 dlvrd:001 submit date:#{submit_date} done date:#{submit_date} stat:#{dlr_status} err:000"
    
    # Build the PDU step by step for clarity
    header = <<
      0::32,  # Placeholder for length - we'll calculate this later
      @deliver_sm::32,
      @esme_rok::32,
      0x00000001::32  # DLR sequence
    >>
    
    body = <<
      0,                # service_type (NULL)
      0x01,             # source_addr_ton (International)
      0x01,             # source_addr_npi (ISDN/E.164)
      "SMPPSIM", 0,    # source_addr with NULL terminator
      0x01,             # dest_addr_ton (International)
      0x01,             # dest_addr_npi (ISDN/E.164)
      "simulator", 0,  # dest_addr with NULL terminator
      0x04,             # esm_class (delivery receipt)
      0x00,             # protocol_id
      0x00,             # priority_flag
      0,                # schedule_delivery_time (NULL)
      0,                # validity_period (NULL)
      0x01,             # registered_delivery = 0x01 (SMSC Receipt Requested)
      0x00,             # replace_if_present_flag
      0x00,             # data_coding
      0x00,             # sm_default_msg_id
      byte_size(receipt)::8,  # sm_length
      receipt::binary        # short_message
    >>
    
    total_length = byte_size(header) + byte_size(body)
    
    # Replace the length placeholder
    response = <<total_length::32>> <> binary_part(header, 4, byte_size(header) - 4) <> body
    
    Logger.info("Port #{port}: Sending DLR for #{message_id} to #{client_addr}")
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.info("Port #{port}: DLR sent successfully")
        
        # Debug: Verify the registered_delivery byte
        <<_len::32, _cmd::32, _status::32, _seq::32, _service_type::8, 
          _source_ton::8, _source_npi::8, "SMPPSIM", 0, 
          _dest_ton::8, _dest_npi::8, "simulator", 0,
          _esm_class::8, _protocol_id::8, _priority_flag::8,
          _schedule_time, _validity_period,
          registered_delivery_byte::8, _rest::binary>> = response
        
        Logger.debug("Port #{port}: registered_delivery = 0x#{Integer.to_string(registered_delivery_byte, 16)}")
        
        # Also verify the date format
        Logger.debug("Port #{port}: Date in DLR: #{submit_date}")
        
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send DLR: #{reason}")
    end
  rescue
    e ->
      Logger.error("Port #{port}: Error sending DLR: #{inspect(e)}", error: e)
  end
end

  defp send_deliver_sm_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @deliver_sm_resp::32,
      @esme_rok::32,
      seq::32
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.debug("Port #{port}: deliver_sm_resp sent to #{client_addr}")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send deliver_sm response to #{client_addr}: #{reason}")
    end
  end

  defp send_enquire_link_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @enquire_link_resp::32,
      @esme_rok::32,
      seq::32
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.debug("Port #{port}: enquire_link_resp sent to #{client_addr}")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send enquire_link response to #{client_addr}: #{reason}")
    end
  end

  defp send_unbind_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @unbind_resp::32,
      @esme_rok::32,
      seq::32
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.info("Port #{port}: unbind_resp sent to #{client_addr}")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send unbind response to #{client_addr}: #{reason}")
    end
    
    Process.sleep(100)
    :gen_tcp.close(socket)
  end

  defp send_generic_nack(socket, seq, client_addr, port, status \\ @esme_rinvcmdid) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @generic_nack::32,
      status::32,
      seq::32
    >>
    
    case :gen_tcp.send(socket, response) do
      :ok ->
        Logger.warning("Port #{port}: generic_nack sent to #{client_addr}")
      {:error, reason} ->
        Logger.error("Port #{port}: Failed to send generic_nack to #{client_addr}: #{reason}")
    end
  end

  def handle_info(msg, state) do
    Logger.debug("Received unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end
end
