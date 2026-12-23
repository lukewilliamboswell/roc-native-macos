"""Send back what comes over TLS, on port 47033, until this program's input ends."""
import socket
import ssl
import sys
import threading

FILES = "tests/apps/tcp/tests/fixtures"


def serve(context, client):
    # A client that refuses the certificate ends the handshake with an error.
    try:
        with context.wrap_socket(client, server_side=True) as connection:
            while data := connection.recv(65536):
                connection.sendall(data)
    except OSError:
        pass


def accept(context, listener):
    while True:
        client, _ = listener.accept()
        threading.Thread(target=serve, args=(context, client), daemon=True).start()


context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(f"{FILES}/chain.pem", f"{FILES}/server-key.pem")
try:
    listener = socket.create_server(("127.0.0.1", 47033))
except OSError:
    sys.exit("taken")
threading.Thread(target=accept, args=(context, listener), daemon=True).start()
print("ready", flush=True)
sys.stdin.read()
