#!/usr/bin/env python3
"""Signs in to a Valkey or Redis OSS server over TLS with a user and a password, and pings it.

The parts `elasticache` and `memorydb` of the proof on AWS itself use it to hold a token of
`aws.tokens` against the service it is for: the token is the password.

    redis_probe.py HOST PORT USER < token      # on the machine of the run
    handler(event, context)                    # as an AWS Lambda function, inside a VPC,
                                               # with {"host", "port", "user", "token"}

It prints, or returns, a JSON object: {"auth": the server's answer to AUTH, "ping": its
answer to PING, "ok": true when they are +OK and +PONG}. Only the standard library: the
function needs no layer.
"""

import json
import socket
import ssl
import sys


def command(*words):
    """One command in the protocol of Redis: an array of bulk strings."""
    out = b"*%d\r\n" % len(words)
    for word in words:
        data = word.encode()
        out += b"$%d\r\n%s\r\n" % (len(data), data)
    return out


def line(stream):
    """The first line of an answer, without its type: `+OK` is `OK`, an error keeps its `-`."""
    answer = stream.readline().decode(errors="replace").rstrip("\r\n")
    return answer[1:] if answer.startswith("+") else answer


def probe(host, port, user, token):
    context = ssl.create_default_context()
    with socket.create_connection((host, port), timeout=15) as plain:
        with context.wrap_socket(plain, server_hostname=host) as tls:
            stream = tls.makefile("rwb")
            stream.write(command("AUTH", user, token))
            stream.flush()
            auth = line(stream)
            ping = ""
            if auth == "OK":
                stream.write(command("PING"))
                stream.flush()
                ping = line(stream)
            return {"auth": auth, "ping": ping, "ok": auth == "OK" and ping == "PONG"}


def handler(event, _context):
    try:
        return probe(event["host"], int(event.get("port", 6379)), event["user"], event["token"])
    except Exception as error:  # the caller reads why, whatever it was
        return {"auth": "", "ping": "", "ok": False, "error": f"{type(error).__name__}: {error}"}


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("usage: redis_probe.py HOST PORT USER < token")
    result = handler({"host": sys.argv[1], "port": sys.argv[2], "user": sys.argv[3], "token": sys.stdin.read().strip()}, None)
    print(json.dumps(result))
    sys.exit(0 if result["ok"] else 1)
