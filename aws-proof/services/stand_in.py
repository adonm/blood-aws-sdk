#!/usr/bin/env python3
"""A stand-in for every AWS service at once, for trying the part `services` without an account.

    aws-proof/services/stand_in.py PORT [MODE]

It listens on 127.0.0.1:PORT, over plain HTTP, and answers every request in the protocol
the request was made in, which it tells from the request alone: the header
`smithy-protocol` (rpcv2Cbor), `x-amz-target` (awsJson), a body that names an `Action`
(awsQuery, ec2Query), and otherwise the service the request was signed for, which is in
its `Authorization` header (restXml for Amazon S3, CloudFront and Route 53, restJson1 for
the rest). What it answers is MODE:

    denied     the refusal of a caller without permission, with a code and a request id
    ok         a success with nothing in it
    signature  the refusal of a signature
    unknown    the answer of a service that does not know the operation
    bare       403 with a page of HTML, as something in front of a service answers
    nonsense   a success whose body is no document of the protocol
    fault      500 with a code

It verifies no signature and knows no operation: it shows that the program of the part `services`
sends a request for each call of its table, reads each kind of answer in each protocol
and sorts it into the class it belongs to (`proof.answer`). What AWS itself answers, only
AWS shows. aws-proof/services/try.sh runs the part `services` against it.
"""
import re
import sys
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODES = ("denied", "ok", "signature", "unknown", "bare", "nonsense", "fault")
REST_XML = ("s3", "cloudfront", "route53")

# mode -> (status, code, message)
ERRORS = {
    "denied": (403, "AccessDeniedException", "User: arn:aws:sts::123456789012:assumed-role/blood-aws-proof/services is not authorized to perform this action"),
    "signature": (403, "InvalidSignatureException", "The request signature we calculated does not match the signature you provided."),
    "unknown": (404, "UnknownOperationException", "The operation is not known."),
    "fault": (500, "InternalFailure", "The stand-in was asked to fail."),
}


def cbor_text(text):
    raw = text.encode("utf-8")
    if len(raw) < 24:
        return bytes([0x60 + len(raw)]) + raw
    if len(raw) < 256:
        return bytes([0x78, len(raw)]) + raw
    return bytes([0x79, len(raw) >> 8, len(raw) & 0xFF]) + raw


def cbor_map(pairs):
    out = bytes([0xA0 + len(pairs)])
    for key, value in pairs:
        out += cbor_text(key) + cbor_text(value)
    return out


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    mode = "denied"

    def log_message(self, *args):
        pass

    def answer(self, status, content_type, body, more=()):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("x-amzn-RequestId", str(uuid.uuid4()))
        for name, value in more:
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def handle_any(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        signed_for = ""
        found = re.search(r"Credential=[^/]+/[^/]+/[^/]+/([^/]+)/aws4_request", self.headers.get("Authorization") or "")
        if found:
            signed_for = found.group(1)
        action = re.search(rb"(?:^|&)Action=([A-Za-z0-9]+)", body)
        if self.headers.get("smithy-protocol") == "rpc-v2-cbor":
            protocol = "cbor"
        elif self.headers.get("x-amz-target"):
            protocol = "json"
        elif action:
            protocol = "ec2" if signed_for == "ec2" else "query"
        elif signed_for in REST_XML:
            protocol = "restxml"
        else:
            protocol = "restjson"

        mode = self.mode
        if mode == "bare":
            self.answer(403, "text/html", b"<html><body><h1>403 Forbidden</h1></body></html>")
            return
        if mode == "nonsense":
            self.answer(200, "text/plain", b"this is no document of any protocol")
            return
        if mode == "ok":
            if protocol == "cbor":
                self.answer(200, "application/cbor", cbor_map([]), [("smithy-protocol", "rpc-v2-cbor")])
            elif protocol in ("json", "restjson"):
                self.answer(200, "application/json", b"{}")
            elif protocol in ("query", "ec2"):
                name = action.group(1).decode("ascii")
                text = "<%sResponse><%sResult></%sResult><ResponseMetadata><RequestId>stand-in</RequestId></ResponseMetadata></%sResponse>" % (name, name, name, name)
                self.answer(200, "text/xml", text.encode("ascii"))
            else:
                self.answer(200, "application/xml", b'<?xml version="1.0" encoding="UTF-8"?><Result></Result>')
            return

        status, code, message = ERRORS[mode]
        if protocol == "cbor":
            self.answer(status, "application/cbor", cbor_map([("__type", "com.amazonaws.standin#" + code), ("message", message)]), [("smithy-protocol", "rpc-v2-cbor")])
        elif protocol == "json":
            text = '{"__type":"com.amazonaws.standin#%s","message":"%s"}' % (code, message)
            self.answer(status, "application/x-amz-json-1.1", text.encode("utf-8"))
        elif protocol == "restjson":
            text = '{"message":"%s"}' % message
            self.answer(status, "application/json", text.encode("utf-8"), [("x-amzn-ErrorType", code + ":http://internal.amazon.com/coral/com.amazonaws.standin/")])
        elif protocol == "query":
            text = "<ErrorResponse><Error><Type>Sender</Type><Code>%s</Code><Message>%s</Message></Error><RequestId>stand-in</RequestId></ErrorResponse>" % (code, message)
            self.answer(status, "text/xml", text.encode("utf-8"))
        elif protocol == "ec2":
            text = "<Response><Errors><Error><Code>%s</Code><Message>%s</Message></Error></Errors><RequestID>stand-in</RequestID></Response>" % (code, message)
            self.answer(status, "text/xml", text.encode("utf-8"))
        elif signed_for == "s3":
            text = '<?xml version="1.0" encoding="UTF-8"?><Error><Code>%s</Code><Message>%s</Message><RequestId>stand-in</RequestId><HostId>stand-in</HostId></Error>' % (code, message)
            self.answer(status, "application/xml", text.encode("utf-8"))
        else:
            text = '<?xml version="1.0"?><ErrorResponse><Error><Type>Sender</Type><Code>%s</Code><Message>%s</Message></Error><RequestId>stand-in</RequestId></ErrorResponse>' % (code, message)
            self.answer(status, "text/xml", text.encode("utf-8"))

    do_GET = handle_any
    do_POST = handle_any
    do_PUT = handle_any
    do_DELETE = handle_any
    do_HEAD = handle_any
    do_PATCH = handle_any


def main(argv):
    if len(argv) not in (2, 3) or not argv[1].isdigit() or (len(argv) == 3 and argv[2] not in MODES):
        sys.stderr.write("usage: stand_in.py PORT [%s]\n" % "|".join(MODES))
        return 2
    Handler.mode = argv[2] if len(argv) == 3 else "denied"
    server = ThreadingHTTPServer(("127.0.0.1", int(argv[1])), Handler)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
