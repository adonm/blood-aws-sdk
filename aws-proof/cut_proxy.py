#!/usr/bin/env python3
"""A proxy that cuts connections in the middle of an answer, for the part `transfer` of the
proof on AWS itself (aws-proof/parts/transfer.sh).

    cut_proxy.py PORT_FILE LOG_FILE CUTS AFTER_BYTES

It listens on a port of 127.0.0.1 that the system chooses, writes the port into PORT_FILE,
and serves `CONNECT host:443` as any HTTPS proxy does: it opens the connection and passes
the bytes on both ways, without reading them (they are TLS). The first CUTS tunnels through
which more than AFTER_BYTES bytes came back from the server are closed at that moment, both
ends at once: what a connection that breaks in the middle of a download looks like to the
client. Every tunnel and every cut is a line of LOG_FILE.

Only hosts of amazonaws.com are connected to, unless CUT_PROXY_ANY_HOST=1 (for trying the
proxy itself against a local server). It runs until it is killed.
"""
import os
import select
import socket
import sys
import threading

lock = threading.Lock()
cuts_left = 0
after_bytes = 0
log_path = ""


def log(line):
    with lock:
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(line + "\n")


def take_cut():
    """True once for each of the cuts that are left."""
    global cuts_left
    with lock:
        if cuts_left > 0:
            cuts_left -= 1
            return True
        return False


def read_head(client):
    """The request head of the client, up to the empty line."""
    head = b""
    while b"\r\n\r\n" not in head:
        more = client.recv(4096)
        if not more:
            return None
        head += more
        if len(head) > 65536:
            return None
    return head


def allowed(host, port):
    if os.environ.get("CUT_PROXY_ANY_HOST") == "1":
        return True
    return port == 443 and (host == "amazonaws.com" or host.endswith(".amazonaws.com"))


def serve(client):
    upstream = None
    try:
        client.settimeout(30)
        head = read_head(client)
        if head is None:
            return
        words = head.split(b"\r\n", 1)[0].decode("latin-1").split()
        if len(words) < 2 or words[0].upper() != "CONNECT" or ":" not in words[1]:
            client.sendall(b"HTTP/1.1 405 Method Not Allowed\r\ncontent-length: 0\r\n\r\n")
            return
        host, _, port = words[1].rpartition(":")
        if not port.isdigit() or not allowed(host, int(port)):
            log(f"refused {words[1]}")
            client.sendall(b"HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\n\r\n")
            return
        upstream = socket.create_connection((host, int(port)), timeout=30)
        client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
        log(f"tunnel {words[1]}")
        client.settimeout(None)
        upstream.settimeout(None)
        came_back = 0
        while True:
            ready, _, _ = select.select([client, upstream], [], [], 300)
            if not ready:
                return
            for side in ready:
                data = side.recv(65536)
                if not data:
                    return
                if side is client:
                    upstream.sendall(data)
                    continue
                came_back += len(data)
                if came_back > after_bytes and take_cut():
                    # Part of what just came is passed on, so that the cut falls inside a
                    # body and not between two answers.
                    client.sendall(data[: len(data) // 2])
                    log(f"cut {words[1]} after {came_back} bytes came back")
                    return
                client.sendall(data)
    except OSError as e:
        log(f"ended: {e}")
    finally:
        for s in (client, upstream):
            if s is not None:
                try:
                    s.close()
                except OSError:
                    pass


def main():
    global cuts_left, after_bytes, log_path
    if len(sys.argv) != 5:
        print(__doc__, file=sys.stderr)
        return 2
    port_file, log_path = sys.argv[1], sys.argv[2]
    cuts_left, after_bytes = int(sys.argv[3]), int(sys.argv[4])
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", 0))
    listener.listen(64)
    open(log_path, "a", encoding="utf-8").close()
    with open(port_file + ".tmp", "w", encoding="utf-8") as f:
        f.write(f"{listener.getsockname()[1]}\n")
    os.replace(port_file + ".tmp", port_file)
    while True:
        client, _ = listener.accept()
        threading.Thread(target=serve, args=(client,), daemon=True).start()


if __name__ == "__main__":
    sys.exit(main())
