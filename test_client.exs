# test_client.exs
defmodule TestClient do
  def start(port) do
    {:ok, socket} = :gen_tcp.connect(~c"localhost", port, [:binary, active: true])
    IO.puts("Connected to port #{port}")
    
    # Send bind
    send_bind(socket)
    
    # Send test message
    Process.send_after(self(), {:send_message, socket}, 1000)
    
    # Listen for responses
    listen(socket)
  end
  
  defp send_bind(socket) do
    body = <<
      "simulator", 0,
      "password", 0,
      "SMPP", 0,
      0x34, 1, 1, "", 0
    >>
    
    pdu = <<
      (byte_size(body) + 16)::32,
      0x00000002::32, 0::32, 1::32,
      body::binary
    >>
    
    :gen_tcp.send(socket, pdu)
    IO.puts("Sent bind request")
  end
  
  defp send_message(socket) do
    body = <<
      0, 1, 1, 12::8, "447700900123", 1, 1, 12::8, "447700900456",
      0, 0, 0, "", 0, "", 0, 1, 0, 0, 0, 16::8, "Test SMPP message"
    >>
    
    pdu = <<
      (byte_size(body) + 16)::32,
      0x00000004::32, 0::32, 2::32,
      body::binary
    >>
    
    :gen_tcp.send(socket, pdu)
    IO.puts("Sent test message")
  end
  
  defp listen(socket) do
    receive do
      {:tcp, ^socket, data} ->
        case data do
          <<_len::32, cmd_id::32, status::32, seq::32, rest::binary>> ->
            case cmd_id do
              0x80000002 -> IO.puts("Bind response: status=#{status}")
              0x80000004 -> 
                <<msg_id::binary>> = String.split(rest, <<0>>) |> hd
                IO.puts("Submit response: msg_id=#{msg_id}")
              0x00000005 -> 
                IO.puts("Received DLR")
                # Send deliver_sm_resp
                resp = <<16::32, 0x80000005::32, 0::32, seq::32>>
                :gen_tcp.send(socket, resp)
              _ -> IO.puts("Unknown response: 0x#{Integer.to_string(cmd_id, 16)}")
            end
        end
        listen(socket)
        
      {:tcp_closed, ^socket} ->
        IO.puts("Connection closed")
        
      {:send_message, ^socket} ->
        send_message(socket)
        Process.send_after(self(), {:send_message, socket}, 5000)
        listen(socket)
    after
      30000 ->
        IO.puts("Timeout")
        :gen_tcp.close(socket)
    end
  end
end

# Test both ports
if length(System.argv()) > 0 do
  port = System.argv() |> hd |> String.to_integer()
  TestClient.start(port)
else
  IO.puts("Usage: elixir test_client.exs <port>")
  IO.puts("Example: elixir test_client.exs 2775")
end
