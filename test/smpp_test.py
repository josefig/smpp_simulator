#!/usr/bin/env python3
"""
SMPP Client for testing SmppSimulator server
Works with both bind_transmitter and bind_transceiver
"""

import socket
import struct
import time
import binascii
import threading
from datetime import datetime

class SMPPClient:
    def __init__(self, host='127.0.0.1', port=2775):
        self.host = host
        self.port = port
        self.socket = None
        self.sequence_number = 1
        self.bound = False
        
    def connect(self):
        """Connect to SMPP server"""
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.socket.settimeout(30)
        self.socket.connect((self.host, self.port))
        print(f"Connected to {self.host}:{self.port}")
        
    def disconnect(self):
        """Disconnect from SMPP server"""
        if self.socket:
            self.socket.close()
            self.socket = None
            self.bound = False
            print("Disconnected")
    
    def send_pdu(self, command_id, body=b'', command_status=0):
        """Send a PDU and return response"""
        # Increment sequence number
        seq = self.sequence_number
        self.sequence_number += 1
        
        # Build PDU
        body_len = len(body)
        total_len = 16 + body_len  # 16 bytes header
        
        # Header: length (4), command_id (4), status (4), sequence (4)
        header = struct.pack('>LLLL', total_len, command_id, command_status, seq)
        pdu = header + body
        
        # Send
        print(f"\nSending PDU: cmd=0x{command_id:08x}, seq={seq}")
        self.socket.send(pdu)
        
        # Receive response
        response = self.receive_pdu()
        return response
    
    def receive_pdu(self):
        """Receive a PDU from server"""
        # Read header (16 bytes)
        header = self.socket.recv(16)
        if len(header) < 16:
            raise Exception("Failed to receive complete header")
        
        # Parse header
        length, command_id, status, sequence = struct.unpack('>LLLL', header)
        
        # Read body if present
        body_len = length - 16
        body = b''
        if body_len > 0:
            body = self.socket.recv(body_len)
            if len(body) < body_len:
                # Read remaining bytes
                remaining = body_len - len(body)
                body += self.socket.recv(remaining)
        
        print(f"Received PDU: cmd=0x{command_id:08x}, seq={sequence}, status={status}, len={length}")
        
        return {
            'length': length,
            'command_id': command_id,
            'status': status,
            'sequence': sequence,
            'body': body
        }
    
    def bind_transmitter(self, system_id='simulator', password='password'):
        """Bind as transmitter"""
        print("\n=== Binding as TRANSMITTER ===")
        
        # Build bind body
        body = system_id.encode() + b'\x00'  # system_id + null
        body += password.encode() + b'\x00'  # password + null
        body += b'\x00'  # system_type (empty) + null
        body += b'\x34'  # interface_version (0x34 = SMPP 3.4)
        body += b'\x00'  # addr_ton
        body += b'\x00'  # addr_npi
        body += b'\x00'  # address_range (empty) + null
        
        # Send bind_transmitter (command_id = 0x00000002)
        response = self.send_pdu(0x00000002, body)
        
        if response['status'] == 0:
            self.bound = True
            print("✓ Bind successful")
            
            # Parse system_id from response
            if response['body']:
                system_id_end = response['body'].find(b'\x00')
                if system_id_end > 0:
                    resp_system_id = response['body'][:system_id_end].decode()
                    print(f"  Server system_id: {resp_system_id}")
        else:
            print(f"✗ Bind failed with status: {response['status']}")
        
        return response
    
    def bind_transceiver(self, system_id='simulator', password='password'):
        """Bind as transceiver (for receiving DLRs)"""
        print("\n=== Binding as TRANSCEIVER ===")
        
        # Build bind body (same as transmitter)
        body = system_id.encode() + b'\x00'  # system_id + null
        body += password.encode() + b'\x00'  # password + null
        body += b'\x00'  # system_type (empty) + null
        body += b'\x34'  # interface_version
        body += b'\x00'  # addr_ton
        body += b'\x00'  # addr_npi
        body += b'\x00'  # address_range (empty) + null
        
        # NOTE: CloudHopper sends 0x00000009 for bind_transceiver (WRONG!)
        # Standard SMPP uses 0x00000002 for bind_transceiver
        # Let's try both...
        
        print("Attempt 1: Using standard command_id 0x00000002")
        response = self.send_pdu(0x00000002, body)
        
        if response['status'] == 0:
            self.bound = True
            print("✓ Bind successful with standard command_id")
            if response['body']:
                system_id_end = response['body'].find(b'\x00')
                if system_id_end > 0:
                    resp_system_id = response['body'][:system_id_end].decode()
                    print(f"  Server system_id: {resp_system_id}")
            return response
        else:
            print(f"Attempt 1 failed with status: {response['status']}")
            
            # Reset sequence for second attempt
            self.sequence_number -= 1
            
            print("\nAttempt 2: Using CloudHopper's command_id 0x00000009")
            response = self.send_pdu(0x00000009, body)
            
            if response['status'] == 0:
                self.bound = True
                print("✓ Bind successful with CloudHopper command_id")
                return response
            else:
                print(f"✗ Both bind attempts failed")
                return response
    
    def submit_sm(self, source_addr='12345', dest_addr='67890', message='Test message', request_dlr=True):
        """Submit a short message"""
        if not self.bound:
            print("Not bound to server!")
            return None
        
        print("\n=== Submitting SMS ===")
        print(f"From: {source_addr}")
        print(f"To: {dest_addr}")
        print(f"Message: {message}")
        
        # Build submit_sm body
        body = b'\x00'  # service_type (empty) + null
        
        # Source address TON/NPI (1 = International, 1 = ISDN/E.164)
        body += b'\x01\x01'
        body += source_addr.encode() + b'\x00'
        
        # Dest address TON/NPI
        body += b'\x01\x01'
        body += dest_addr.encode() + b'\x00'
        
        # ESM class (0x04 for delivery receipt if requested)
        esm_class = 0x04 if request_dlr else 0x00
        body += struct.pack('B', esm_class)
        
        # Protocol ID, priority flag, schedule delivery, validity period
        body += b'\x00\x00\x00\x00'
        
        # Registered delivery (1 = request DLR)
        registered_delivery = 0x01 if request_dlr else 0x00
        body += struct.pack('B', registered_delivery)
        
        # Replace if present flag, data coding, SM default msg ID
        body += b'\x00\x00\x00'
        
        # Message length and content
        message_bytes = message.encode('utf-8')
        body += struct.pack('B', len(message_bytes))
        body += message_bytes
        
        # Send submit_sm (command_id = 0x00000004)
        response = self.send_pdu(0x00000004, body)
        
        if response['status'] == 0 and response['body']:
            # Parse message_id from response
            msg_id_end = response['body'].find(b'\x00')
            if msg_id_end > 0:
                message_id = response['body'][:msg_id_end].decode()
                print(f"✓ Message submitted successfully!")
                print(f"  Message ID: {message_id}")
                
                if request_dlr:
                    print(f"  DLR requested - will arrive in ~2 seconds")
            else:
                print("✓ Message submitted (no message_id in response)")
        else:
            print(f"✗ Message submission failed with status: {response['status']}")
        
        return response
    
    def enquire_link(self):
        """Send enquire_link to keep connection alive"""
        if not self.bound:
            print("Not bound to server!")
            return None
        
        print("\n=== Sending enquire_link ===")
        response = self.send_pdu(0x00000015)  # enquire_link
        
        if response['status'] == 0:
            print("✓ enquire_link successful")
        else:
            print(f"✗ enquire_link failed with status: {response['status']}")
        
        return response
    
    def unbind(self):
        """Unbind from server"""
        if not self.bound:
            print("Not bound to server!")
            return None
        
        print("\n=== Unbinding ===")
        response = self.send_pdu(0x00000006)  # unbind
        
        if response['status'] == 0:
            print("✓ Unbind successful")
            self.bound = False
        else:
            print(f"✗ Unbind failed with status: {response['status']}")
        
        return response
    
    def listen_for_dlr(self, timeout=10):
        """Listen for delivery receipts (DLRs)"""
        print(f"\n=== Listening for DLRs (timeout: {timeout}s) ===")
        
        start_time = time.time()
        dlr_count = 0
        
        while time.time() - start_time < timeout:
            try:
                # Set socket timeout for non-blocking check
                self.socket.settimeout(1.0)
                
                # Try to receive data
                header = self.socket.recv(16)
                if header:
                    # Parse header
                    length, command_id, status, sequence = struct.unpack('>LLLL', header[:16])
                    
                    # Read body if present
                    body_len = length - 16
                    body = b''
                    if body_len > 0:
                        body = self.socket.recv(body_len)
                    
                    if command_id == 0x00000005:  # deliver_sm (DLR)
                        dlr_count += 1
                        print(f"\n=== DLR #{dlr_count} Received ===")
                        print(f"Command ID: 0x{command_id:08x} (deliver_sm)")
                        print(f"Sequence: {sequence}")
                        print(f"Status: {status}")
                        
                        # Parse DLR body
                        if body:
                            # Skip to short message field
                            # Find SM length byte
                            sm_length_offset = -1
                            for i in range(len(body) - 1):
                                if i > 50:  # SM length should be in first part of PDU
                                    break
                                # SM length is a single byte before the message
                                try:
                                    sm_length = body[i]
                                    if i + 1 + sm_length <= len(body):
                                        sm_start = i + 1
                                        sm_end = sm_start + sm_length
                                        if sm_end <= len(body):
                                            dlr_text = body[sm_start:sm_end].decode('utf-8', errors='ignore')
                                            if 'id:' in dlr_text and 'stat:' in dlr_text:
                                                print(f"DLR text: {dlr_text}")
                                                # Parse DLR fields
                                                lines = dlr_text.split()
                                                for line in lines:
                                                    if line.startswith('id:'):
                                                        print(f"  Message ID: {line[3:]}")
                                                    elif line.startswith('stat:'):
                                                        print(f"  Status: {line[5:]}")
                                                    elif line.startswith('err:'):
                                                        print(f"  Error code: {line[4:]}")
                                                break
                                except:
                                    continue
                        
                        # Send deliver_sm_resp
                        resp_header = struct.pack('>LLLL', 17, 0x80000005, 0, sequence)
                        self.socket.send(resp_header + b'\x00')
                        print("✓ deliver_sm_resp sent")
                    
                    elif command_id == 0x00000015:  # enquire_link from server
                        # Respond to enquire_link
                        resp_header = struct.pack('>LLLL', 16, 0x80000015, 0, sequence)
                        self.socket.send(resp_header)
                        print(f"Received enquire_link, responded")
                    
                    else:
                        print(f"Received unexpected PDU: cmd=0x{command_id:08x}")
                
            except socket.timeout:
                # No data received, continue waiting
                continue
            except Exception as e:
                print(f"Error receiving DLR: {e}")
                break
        
        print(f"\nDLR listening finished. Received {dlr_count} DLR(s)")
        return dlr_count

def test_bind_transmitter():
    """Test binding as transmitter"""
    client = SMPPClient('127.0.0.1', 2775)
    
    try:
        client.connect()
        client.bind_transmitter()
        
        # Send a test message
        client.submit_sm(
            source_addr='12345',
            dest_addr='67890',
            message='Hello from Python SMPP client (transmitter bind)!',
            request_dlr=False  # Transmitter can't receive DLRs
        )
        
        # Send enquire_link
        client.enquire_link()
        
        client.unbind()
        
    except Exception as e:
        print(f"Error: {e}")
    finally:
        client.disconnect()

def test_bind_transceiver_with_dlr():
    """Test binding as transceiver and receiving DLRs"""
    client = SMPPClient('127.0.0.1', 2775)
    
    try:
        client.connect()
        
        # Try standard bind first
        response = client.bind_transceiver()
        
        if client.bound:
            # Send a message WITH DLR request
            client.submit_sm(
                source_addr='12345',
                dest_addr='67890',
                message='Hello from Python SMPP client (transceiver bind with DLR)!',
                request_dlr=True
            )
            
            # Send another message
            time.sleep(1)
            client.submit_sm(
                source_addr='54321',
                dest_addr='09876',
                message='Second test message with DLR',
                request_dlr=True
            )
            
            # Listen for DLRs
            dlr_thread = threading.Thread(target=client.listen_for_dlr, args=(15,))
            dlr_thread.start()
            
            # Send enquire_links while waiting for DLRs
            for i in range(3):
                time.sleep(3)
                if client.bound:
                    client.enquire_link()
            
            dlr_thread.join()
            
            client.unbind()
        else:
            print("Failed to bind, skipping message submission")
        
    except Exception as e:
        print(f"Error: {e}")
        import traceback
        traceback.print_exc()
    finally:
        client.disconnect()

def test_multiple_ports():
    """Test both server ports"""
    print("\n" + "="*60)
    print("Testing port 2775 (DELIVRD DLRs)")
    print("="*60)
    
    client1 = SMPPClient('127.0.0.1', 2775)
    try:
        client1.connect()
        client1.bind_transmitter()
        client1.submit_sm(request_dlr=True)
        time.sleep(3)  # Wait for DLR
        client1.unbind()
    except Exception as e:
        print(f"Port 2775 error: {e}")
    finally:
        client1.disconnect()
    
    print("\n" + "="*60)
    print("Testing port 2776 (UNDELIV DLRs)")
    print("="*60)
    
    client2 = SMPPClient('127.0.0.1', 2776)
    try:
        client2.connect()
        client2.bind_transmitter()
        client2.submit_sm(request_dlr=True)
        time.sleep(3)  # Wait for DLR
        client2.unbind()
    except Exception as e:
        print(f"Port 2776 error: {e}")
    finally:
        client2.disconnect()

def interactive_test():
    """Interactive test menu"""
    client = None
    
    while True:
        print("\n" + "="*60)
        print("SMPP Client Test Menu")
        print("="*60)
        print("1. Connect to server")
        print("2. Bind as transmitter")
        print("3. Bind as transceiver")
        print("4. Send test message")
        print("5. Send enquire_link")
        print("6. Listen for DLRs")
        print("7. Unbind")
        print("8. Disconnect")
        print("9. Test both ports (2775 & 2776)")
        print("0. Exit")
        print("="*60)
        
        choice = input("Enter choice: ").strip()
        
        if choice == '1':
            host = input("Host [127.0.0.1]: ").strip() or '127.0.0.1'
            port = input("Port [2775]: ").strip() or '2775'
            try:
                port = int(port)
                client = SMPPClient(host, port)
                client.connect()
            except Exception as e:
                print(f"Connection error: {e}")
        
        elif choice == '2':
            if client and client.socket:
                client.bind_transmitter()
            else:
                print("Not connected!")
        
        elif choice == '3':
            if client and client.socket:
                client.bind_transceiver()
            else:
                print("Not connected!")
        
        elif choice == '4':
            if client and client.bound:
                source = input("Source address [12345]: ").strip() or '12345'
                dest = input("Destination address [67890]: ").strip() or '67890'
                message = input("Message [Test message]: ").strip() or 'Test message'
                dlr = input("Request DLR? (y/n) [y]: ").strip().lower() or 'y'
                request_dlr = dlr == 'y'
                client.submit_sm(source, dest, message, request_dlr)
            else:
                print("Not bound to server!")
        
        elif choice == '5':
            if client and client.bound:
                client.enquire_link()
            else:
                print("Not bound to server!")
        
        elif choice == '6':
            if client and client.bound:
                timeout = input("Timeout in seconds [10]: ").strip() or '10'
                try:
                    timeout = int(timeout)
                    # Run in background thread
                    import threading
                    thread = threading.Thread(target=client.listen_for_dlr, args=(timeout,))
                    thread.daemon = True
                    thread.start()
                    print(f"Started DLR listener in background (timeout: {timeout}s)")
                except ValueError:
                    print("Invalid timeout")
            else:
                print("Not bound to server!")
        
        elif choice == '7':
            if client and client.bound:
                client.unbind()
            else:
                print("Not bound to server!")
        
        elif choice == '8':
            if client:
                client.disconnect()
                client = None
                print("Disconnected")
            else:
                print("Not connected!")
        
        elif choice == '9':
            test_multiple_ports()
        
        elif choice == '0':
            if client:
                client.disconnect()
            print("Goodbye!")
            break
        
        else:
            print("Invalid choice!")

if __name__ == "__main__":
    print("SMPP Client for SmppSimulator Testing")
    print("="*60)
    
    # Uncomment one of these tests:
    
    # Test 1: Simple transmitter bind (always works)
    # test_bind_transmitter()
    
    # Test 2: Transceiver bind with DLR reception
    # test_bind_transceiver_with_dlr()
    
    # Test 3: Interactive menu
    interactive_test()
