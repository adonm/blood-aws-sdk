#!/usr/bin/env python3
"""Runs the program of the guide's page on telemetry against two stand-ins, and checks what
each of them received.

    scripts/telemetry-stand-ins.py PROGRAM

PROGRAM is `telemetry.example.main`, built (scripts/check-telemetry.sh builds it and calls
this). It is run once, with made-up credentials, against two servers this script starts on
ports of this machine that the system picks:

- one that answers as Amazon SQS: the first request with a 500 `InternalFailure`, which the
  retry layer gets past, and the second with two queues;
- one that takes what is posted to it, as an OpenTelemetry collector takes spans over
  OTLP/HTTP (`/v1/traces`), here as JSON.

What is checked: the two requests are tries of one call (`amz-sdk-request`), are signed with
`traceparent` among the signed headers, and carry one `traceparent` and no other trace header;
the collector got one export with two spans of one trace, the span of the program and under it
the CLIENT span of the call, whose id is the one the requests carried, with the attributes the
semantic conventions name and one event a try; and the program printed the queues, what the
collector took, and the metrics of one call that needed two tries.

Each stand-in answers every connection on a thread of its own, so a client that keeps one
connection open and opens a second is answered on both, and gives a connection that says
nothing for REQUEST_TIMEOUT seconds up, so no thread is left reading from one.

Neither stand-in is the real thing: nothing here shows that Amazon SQS, AWS X-Ray or a
collector accepts what the program sends, only that the program sends what the library says.

The exit status: 0, 1 when a check fails or the program does, 2 for a wrong command line.
Python 3.8 or later, and nothing outside its standard library.
"""
import json
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# How long the program may take, in seconds: it makes two requests and one export.
PROGRAM_TIMEOUT = 120

# How long a stand-in waits on one connection, in seconds, for a request, for the rest of
# one, or for its answer to be taken.
REQUEST_TIMEOUT = 30


class Received:
    """What the two stand-ins were sent, in the order it came."""

    def __init__(self):
        self.lock = threading.Lock()
        self.aws = []
        self.otlp = []


def handler(received, kind):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        # The socket of each connection gets this timeout (socketserver.StreamRequestHandler),
        # and http.server closes a connection whose next request does not come within it.
        timeout = REQUEST_TIMEOUT

        def do_POST(self):
            try:
                self.answer()
            except OSError:
                # The body did not come whole or the answer was not taken, in time or at
                # all: this connection is over, and the checks say what is missing.
                self.close_connection = True

        def answer(self):
            body = self.rfile.read(int(self.headers.get('content-length', '0')))
            entry = {'path': self.path, 'headers': {k.lower(): v for k, v in self.headers.items()},
                     'names': [k.lower() for k in self.headers.keys()], 'body': body}
            if kind == 'aws':
                with received.lock:
                    received.aws.append(entry)
                    count = len(received.aws)
                if count == 1:
                    status, out = 500, b'{"__type":"InternalFailure","message":"try again"}'
                else:
                    status, out = 200, b'{"QueueUrls":["http://127.0.0.1/000000000000/a","http://127.0.0.1/000000000000/b"]}'
                content_type = 'application/x-amz-json-1.0'
                request_id = 'stand-in-%d' % count
            else:
                with received.lock:
                    received.otlp.append(entry)
                status, out = 200, b'{}'
                content_type = 'application/json'
                request_id = ''
            self.send_response(status)
            self.send_header('content-type', content_type)
            if request_id:
                self.send_header('x-amzn-requestid', request_id)
            self.send_header('content-length', str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        def log_message(self, *args):
            pass

    return Handler


def attributes(holder):
    """The attributes of a span or an event of OTLP/JSON, as a dict of their values."""
    out = {}
    for one in holder.get('attributes', []):
        value = one['value']
        out[one['key']] = value.get('stringValue', value.get('intValue', value.get('boolValue')))
    return out


def check(received, printed):
    """The findings: one line for each thing that is not as it should be."""
    wrong = []

    def expect(what, ok):
        if not ok:
            wrong.append(what)

    # The requests.
    aws = received.aws
    expect('two requests to the stand-in for SQS, and there were %d' % len(aws), len(aws) == 2)
    parents = []
    for number, req in enumerate(aws, start=1):
        headers = req['headers']
        expect('request %d is ListQueues' % number, headers.get('x-amz-target') == 'AmazonSQS.ListQueues')
        expect('request %d says it is try %d of 3' % (number, number), headers.get('amz-sdk-request') == 'attempt=%d; max=3' % number)
        expect('request %d carries one traceparent' % number, req['names'].count('traceparent') == 1)
        expect('request %d carries no tracestate and no X-Amzn-Trace-Id' % number,
               'tracestate' not in headers and 'x-amzn-trace-id' not in headers)
        signed = headers.get('authorization', '').partition('SignedHeaders=')[2].partition(',')[0].split(';')
        expect('request %d is signed with traceparent among the signed headers' % number, 'traceparent' in signed)
        parents.append(headers.get('traceparent', ''))
    expect('both requests carry the same traceparent', len(set(parents)) == 1)
    parent = (parents[0] if parents else '').split('-')
    expect('the traceparent has four parts', len(parent) == 4)

    # The export.
    otlp = received.otlp
    expect('one export to the stand-in for a collector, and there were %d' % len(otlp), len(otlp) == 1)
    spans = []
    for post in otlp:
        expect('the export is posted to /v1/traces', post['path'] == '/v1/traces')
        expect('the export is JSON', 'json' in post['headers'].get('content-type', ''))
        try:
            document = json.loads(post['body'])
        except ValueError:
            wrong.append('the export is not JSON that can be read')
            continue
        for resource in document.get('resourceSpans', []):
            expect('the resource is the program', attributes(resource.get('resource', {})).get('service.name') == 'blood-aws-example')
            for scope in resource.get('scopeSpans', []):
                spans.extend(scope.get('spans', []))
    expect('two spans, and there were %d' % len(spans), len(spans) == 2)
    calls = [s for s in spans if s.get('name') == 'SQS.ListQueues']
    programs = [s for s in spans if s.get('name') == 'list-queues']
    expect('one span SQS.ListQueues and one span list-queues', len(calls) == 1 and len(programs) == 1)
    if len(calls) == 1 and len(programs) == 1 and len(parent) == 4:
        call, program = calls[0], programs[0]
        expect('the span of the call is a CLIENT span', call.get('kind') == 3)
        expect('the span of the call is a child of the span of the program',
               call.get('parentSpanId') == program.get('spanId') and call.get('traceId') == program.get('traceId'))
        expect('the span of the program has no parent', not program.get('parentSpanId'))
        expect('the requests carried the trace and the span of the call',
               parent[1] == call.get('traceId') and parent[2] == call.get('spanId'))
        said = attributes(call)
        for key, value in (('rpc.system', 'aws-api'), ('rpc.service', 'SQS'), ('rpc.method', 'ListQueues'),
                           ('cloud.region', 'eu-west-1'), ('http.response.status_code', '200'),
                           ('aws.request_id', 'stand-in-2')):
            expect('the span of the call has %s=%s, not %r' % (key, value, said.get(key)), str(said.get(key)) == value)
        expect('the span of a call that succeeded at its second try has no error.type', 'error.type' not in said)
        expect('the span of a call that succeeded has no status of error', call.get('status', {}).get('code', 0) != 2)
        events = [e for e in call.get('events', []) if e.get('name') == 'aws.attempt']
        expect('one event a try, and there were %d' % len(events), len(events) == 2)
        if len(events) == 2:
            first, second = attributes(events[0]), attributes(events[1])
            expect('the first try is told as a 500 InternalFailure of request stand-in-1',
                   str(first.get('http.response.status_code')) == '500' and first.get('error.type') == 'InternalFailure'
                   and first.get('aws.request_id') == 'stand-in-1' and str(first.get('http.request.resend_count')) == '0')
            expect('the second try is told as a 200 of request stand-in-2, the first resend',
                   str(second.get('http.response.status_code')) == '200' and 'error.type' not in second
                   and second.get('aws.request_id') == 'stand-in-2' and str(second.get('http.request.resend_count')) == '1')

    # What the program printed.
    for line in ('2 SQS queues in eu-west-1', 'the collector took 2 spans',
                 'aws_call_attempts_total{service="SQS",operation="ListQueues"} 2',
                 'aws_call_duration_seconds_count{service="SQS",operation="ListQueues",error_type=""} 1'):
        expect('the program prints the line: %s' % line, line in printed.splitlines())
    expect('the program counts no call that failed', 'aws_call_errors_total{' not in printed)
    return wrong


def main(argv):
    if len(argv) != 2 or argv[1].startswith('-'):
        sys.stderr.write('usage: telemetry-stand-ins.py PROGRAM\n')
        return 2
    program = os.path.abspath(argv[1])
    received = Received()
    servers = [ThreadingHTTPServer(('127.0.0.1', 0), handler(received, kind)) for kind in ('aws', 'otlp')]
    for server in servers:
        # The threads of the connections end with the script, whatever they wait for.
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
    aws_port, otlp_port = (server.server_address[1] for server in servers)

    # The program is given only what it needs: no credentials, profile or proxy of this machine.
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(('AWS_', 'OTEL_')) and key.lower() not in ('http_proxy', 'https_proxy', 'all_proxy')}
    env.update({
        'AWS_REGION': 'eu-west-1',
        'AWS_ACCESS_KEY_ID': 'AKIDEXAMPLE',
        'AWS_SECRET_ACCESS_KEY': 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY',
        'AWS_ENDPOINT_URL': 'http://127.0.0.1:%d' % aws_port,
        'AWS_EC2_METADATA_DISABLED': 'true',
        'AWS_SHARED_CREDENTIALS_FILE': os.devnull,
        'AWS_CONFIG_FILE': os.devnull,
        'OTEL_EXPORTER_OTLP_ENDPOINT': 'http://127.0.0.1:%d' % otlp_port,
        'OTEL_EXPORTER_OTLP_PROTOCOL': 'http/json',
        'NO_PROXY': '127.0.0.1',
        'no_proxy': '127.0.0.1',
    })
    try:
        ran = subprocess.run([program], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             timeout=PROGRAM_TIMEOUT, check=False)
    except subprocess.TimeoutExpired:
        sys.stderr.write('telemetry-stand-ins.py: the program did not end within %d seconds\n' % PROGRAM_TIMEOUT)
        return 1
    finally:
        for server in servers:
            server.shutdown()
    printed = ran.stdout.decode('utf-8', 'replace')
    sys.stdout.write(printed)
    sys.stderr.write(ran.stderr.decode('utf-8', 'replace'))
    if ran.returncode != 0:
        sys.stderr.write('telemetry-stand-ins.py: the program ended with status %d\n' % ran.returncode)
        return 1
    wrong = check(received, printed)
    for what in wrong:
        sys.stderr.write('telemetry-stand-ins.py: not so: %s\n' % what)
    if wrong:
        return 1
    print('ok: 2 requests with the trace of their call, 1 export of 2 spans, and the metrics of 1 call')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
