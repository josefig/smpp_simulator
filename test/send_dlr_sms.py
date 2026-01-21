import socket
import struct
import time

def send_submit_sm_with_dlr():
    """Send a submit_sm that definitely requests DLR"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.connect(('127.0.0.1', 2775))
    
    # 1. Bind first
    print("1. Binding...")
    system_id = b'simulator'
    password = b'password'
    
    bind_body = (
        system_id + b'\x00' +
        password + b'\x00' +
        b'\x00' +  # system_type (empty)
        b'\x34' +  # interface_version
        b'\x00' +  # addr_ton
        b'\x00' +  # addr_npi
        b'\x00'    # address_range (empty)
    )
    
    bind_header = struct.pack('>LLLL', 16 + len(bind_body), 0x00000002, 0, 1)
    sock.send(bind_header + bind_body)
    
    # Read bind response
    resp = sock.recv(1024)
    print(f"   Bind response: {len(resp)} bytes")
    
    # 2. Send submit_sm with DLR request
    print("\n2. Sending submit_sm WITH DLR request...")
    
    # Build the PDU step by step
    service_type = b'\x00'  # empty
    
    # Source address
    source_ton = b'\x01'    # International
    source_npi = b'\x01'    # ISDN/E.164
    source_addr = b'12345\x00'
    
    # Destination address
    dest_ton = b'\x01'      # International
    dest_npi = b'\x01'      # ISDN/E.164
    dest_addr = b'67890\x00'
    
    # ESM class and protocol
    esm_class = b'\x00'     # Default
    protocol_id = b'\x00'   # Default
    priority_flag = b'\x00' # Normal priority
    
    # Delivery times
    schedule_delivery_time = b'\x00'  # Immediate
    validity_period = b'\x00'         # Default
    
    # THIS IS THE KEY FIELD!
    registered_delivery = b'\x01'     # 0x01 = SMSC Delivery Receipt
    
    # Other fields
    replace_if_present = b'\x00'
    data_coding = b'\x00'    # SMSC Default Alphabet
    sm_default_msg_id = b'\x00'
    
    # Message
    message = b'Test message with DLR'
    sm_length = struct.pack('B', len(message))
    
    # Build the complete body
    body = (
        service_type +
        source_ton + source_npi + source_addr +
        dest_ton + dest_npi + dest_addr +
        esm_class +
        protocol_id +
        priority_flag +
        schedule_delivery_time +
        validity_period +
        registered_delivery +  # <-- DLR REQUEST!
        replace_if_present +
        data_coding +
        sm_default_msg_id +
        sm_length +
        message
    )
    
    # Send submit_sm
    submit_header = struct.pack('>LLLL', 16 + len(body), 0x00000004, 0, 2)
    sock.send(submit_header + body)
    
    print(f"   Sent submit_sm: {16 + len(body)} total bytes")
    print(f"   Body length: {len(body)} bytes")
    print(f"   registered_delivery field: 0x01 (DLR requested)")
    
    # 3. Get response
    resp = sock.recv(1024)
    if len(resp) >= 16:
        length, cmd, status, seq = struct.unpack('>LLLL', resp[:16])
        print(f"\n3. Submit response:")
        print(f"   Length: {length}")
        print(f"   Command: 0x{cmd:08x}")
        print(f"   Status: {status} ({'OK' if status == 0 else 'Error'})")
        print(f"   Sequence: {seq}")
        
        if len(resp) > 16:
            # Try to get message_id
            try:
                # Message ID is null-terminated after header
                msg_id_end = resp.find(b'\x00', 16)
                if msg_id_end > 16:
                    message_id = resp[16:msg_id_end].decode('ascii')
                    print(f"   Message ID: {message_id}")
            except:
                pass
    
    # 4. Wait for DLR
    print("\n4. Waiting for DLR (10 seconds)...")
    sock.settimeout(11.0)
    
    try:
        dlr_data = sock.recv(1024)
        if dlr_data:
            print(f"   DLR received! {len(dlr_data)} bytes")
            
            if len(dlr_data) >= 16:
                length, cmd, status, seq = struct.unpack('>LLLL', dlr_data[:16])
                print(f"   DLR Command: 0x{cmd:08x} (should be 0x00000005)")
                print(f"   DLR Sequence: {seq}")
                
                # Try to extract DLR text
                if len(dlr_data) > 50:
                    # Look for receipt pattern
                    for i in range(50, min(200, len(dlr_data))):
                        try:
                            if dlr_data[i:i+3] == b'id:':
                                end = dlr_data.find(b'\x00', i)
                                if end == -1:
                                    end = len(dlr_data)
                                receipt = dlr_data[i:end].decode('ascii', errors='ignore')
                                print(f"   Receipt: {receipt}")
                                break
                        except:
                            continue
                
                # Send deliver_sm_resp
                dlr_resp = struct.pack('>LLLL', 17, 0x80000005, 0, seq) + b'\x00'
                sock.send(dlr_resp)
                print("   Sent deliver_sm_resp")
        else:
            print("   No DLR received (connection closed)")
    except socket.timeout:
        print("   Timeout waiting for DLR")
    except Exception as e:
        print(f"   Error: {e}")
    
    # 5. Unbind
    print("\n5. Unbinding...")
    unbind_header = struct.pack('>LLLL', 16, 0x00000006, 0, 3)
    sock.send(unbind_header)
    
    try:
        resp = sock.recv(1024)
        print(f"   Unbind response: {len(resp)} bytes")
    except:
        pass
    
    sock.close()
    print("\nTest complete!")

if __name__ == "__main__":
    send_submit_sm_with_dlr()
