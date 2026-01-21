defmodule SmppSimulator.Server do
  use GenServer
  require Logger

  @bind_transceiver_resp_command_id 0x80000002
  @submit_sm_resp_command_id 0x80000004
  @deliver_sm_command_id 0x00000005
  @deliver_sm_resp_command_id 0x80000005
  @enquire_link_resp_command_id 0x80000015
  @unbind_resp_command_id 0x80000006
  @generic_nack_command_id 0x80000000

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
    client_loop(socket, client_addr, port, dlr_status, %{bound: false})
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

  defp handle_pdu(0x00000002, seq, socket, data, client_addr, port, dlr_status, state) do
    # bind_transmitter or bind_transceiver
    if is_bind_request?(data) do
      Logger.info("Port #{port}: Client bound: #{client_addr}")
      send_bind_response(socket, seq, client_addr, port)
      %{state | bound: true}
    else
      send_generic_nack(socket, seq, client_addr, port, 0x00000003)
      state
    end
  end

  defp handle_pdu(0x00000004, seq, socket, data, client_addr, port, dlr_status, state) do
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
          send_generic_nack(socket, seq, client_addr, port, 0x00000003)
      end
    else
      send_generic_nack(socket, seq, client_addr, port, 0x0000000D)
    end
    state
  end

  defp handle_pdu(0x00000005, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # deliver_sm (MO message from client)
    Logger.info("Port #{port}: Received deliver_sm (MO) from #{client_addr}")
    send_deliver_sm_response(socket, seq, client_addr, port)
    state
  end

  defp handle_pdu(0x80000005, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # deliver_sm_resp (response to our DLR)
    Logger.info("Port #{port}: Received deliver_sm_resp from #{client_addr} for DLR")
    state
  end

  defp handle_pdu(0x00000015, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # enquire_link
    Logger.debug("Port #{port}: enquire_link from #{client_addr}")
    send_enquire_link_response(socket, seq, client_addr, port)
    state
  end

  defp handle_pdu(0x00000006, seq, socket, _data, client_addr, port, _dlr_status, state) do
    # unbind
    Logger.info("Port #{port}: unbind from #{client_addr}")
    send_unbind_response(socket, seq, client_addr, port)
    %{state | bound: false}
  end

  defp handle_pdu(cmd, seq, socket, _data, client_addr, port, _dlr_status, state) do
    Logger.warning("Port #{port}: Unsupported command 0x#{Integer.to_string(cmd, 16)} from #{client_addr}")
    send_generic_nack(socket, seq, client_addr, port)
    state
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
            <<registered_delivery::8, rest9::binary>> ->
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

  defp is_bind_request?(data) do
    case data do
      <<_len::32, _cmd::32, _status::32, _seq::32, rest::binary>> ->
        case parse_cstring(rest) do
          {"simulator", _} -> true
          _ -> false
        end
      _ ->
        false
    end
  end

  # Response sending functions

  defp send_bind_response(socket, seq, client_addr, port) do
    system_id = "smpp_simulator"
    system_id_len = byte_size(system_id) + 1
    total_length = 16 + system_id_len
    
    response = <<
      total_length::32,
      @bind_transceiver_resp_command_id::32,
      0x00000000::32,
      seq::32,
      system_id::binary, 0
    >>
    
    :gen_tcp.send(socket, response)
    Logger.info("Port #{port}: bind_transceiver_resp sent to #{client_addr}")
  end

  defp send_submit_sm_response(socket, seq, client_addr, port, message_id) do
    message_id_len = byte_size(message_id) + 1
    total_length = 16 + message_id_len
    
    response = <<
      total_length::32,
      @submit_sm_resp_command_id::32,
      0x00000000::32,
      seq::32,
      message_id::binary, 0
    >>
    
    :gen_tcp.send(socket, response)
    Logger.info("Port #{port}: submit_sm_resp sent to #{client_addr} (msg_id: #{message_id})")
  end

  defp send_delivery_receipt(socket, message_id, client_addr, port, dlr_status) do
    try do
      # SMPP delivery receipt
      receipt = "id:#{message_id} sub:001 dlvrd:001 submit date:200101000000 done date:200101000000 stat:#{dlr_status} err:000"
      
      # Build deliver_sm PDU
      source_addr = "SMPPSIM"
      dest_addr = "simulator"
      
      source_addr_len = byte_size(source_addr) + 1
      dest_addr_len = byte_size(dest_addr) + 1
      receipt_len = byte_size(receipt)
      
      # Fixed fields: 21 bytes
      total_length = 16 + 21 + source_addr_len + dest_addr_len + receipt_len
      
      response = <<
        total_length::32,
        @deliver_sm_command_id::32,
        0x00000000::32,
        0x00000001::32,  # DLR sequence
        0,                # service_type
        0x01,             # source_addr_ton
        0x01,             # source_addr_npi
        source_addr::binary, 0,
        0x01,             # dest_addr_ton
        0x01,             # dest_addr_npi
        dest_addr::binary, 0,
        0x04,             # esm_class (delivery receipt)
        0x00,             # protocol_id
        0x00,             # priority_flag
        0,                # schedule_delivery_time
        0,                # validity_period
        0x00,             # registered_delivery
        0x00,             # replace_if_present_flag
        0x00,             # data_coding
        0x00,             # sm_default_msg_id
        receipt_len::8,   # sm_length
        receipt::binary   # short_message
      >>
      
      Logger.info("Port #{port}: Sending DLR for #{message_id} to #{client_addr}")
      
      case :gen_tcp.send(socket, response) do
        :ok ->
          Logger.info("Port #{port}: DLR sent successfully")
        {:error, reason} ->
          Logger.error("Port #{port}: Failed to send DLR: #{reason}")
      end
    rescue
      e ->
        Logger.error("Port #{port}: Error sending DLR: #{inspect(e)}")
    end
  end

  defp send_deliver_sm_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x11,  # Length: 17 bytes
      @deliver_sm_resp_command_id::32,
      0x00000000::32,          # ESME_ROK
      seq::32,
      0                        # message_id (empty for deliver_sm_resp)
    >>
    
    :gen_tcp.send(socket, response)
    Logger.debug("Port #{port}: deliver_sm_resp sent to #{client_addr}")
  end

  defp send_enquire_link_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @enquire_link_resp_command_id::32,
      0x00000000::32,          # ESME_ROK
      seq::32
    >>
    
    :gen_tcp.send(socket, response)
    Logger.debug("Port #{port}: enquire_link_resp sent to #{client_addr}")
  end

  defp send_unbind_response(socket, seq, client_addr, port) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @unbind_resp_command_id::32,
      0x00000000::32,          # ESME_ROK
      seq::32
    >>
    
    :gen_tcp.send(socket, response)
    Logger.info("Port #{port}: unbind_resp sent to #{client_addr}")
    
    Process.sleep(100)
    :gen_tcp.close(socket)
  end

  defp send_generic_nack(socket, seq, client_addr, port, status \\ 0x00000008) do
    response = <<
      0x00, 0x00, 0x00, 0x10,  # Length: 16 bytes
      @generic_nack_command_id::32,
      status::32,
      seq::32
    >>
    
    :gen_tcp.send(socket, response)
    Logger.warning("Port #{port}: generic_nack sent to #{client_addr}")
  end

  def handle_info(msg, state) do
    Logger.debug("Received unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end
end
