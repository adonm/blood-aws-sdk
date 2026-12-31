#!/usr/bin/env python3
"""Runs the program of the guide's page on telemetry against a stand-in for Amazon SQS and a
collector, and checks what each of them received.

    scripts/telemetry-stand-ins.py PROGRAM
    scripts/telemetry-stand-ins.py --collector OTELCOL PROGRAM

PROGRAM is `telemetry.example.main`, built (scripts/check-telemetry.sh builds it and calls
this). It is run with made-up credentials against servers on ports of this machine that the
system picks:

- one that answers as Amazon SQS: the first request with a 500 `InternalFailure`, which the
  retry layer gets past, and the second with two queues. The same server answers as AWS
  X-Ray where the program asks for its sampling rules (`POST /GetSamplingRules`), with two
  rules: one for the program by its name, which records everything, and the `Default`;
- without `--collector`, one that takes what is posted to it, as an OpenTelemetry collector
  takes spans (`/v1/traces`) and metrics (`/v1/metrics`) over OTLP/HTTP, here as JSON;
- with `--collector OTELCOL`, the OpenTelemetry Collector itself: OTELCOL is the program
  `otelcol` of a release of opentelemetry-collector-releases (scripts/fetch-otelcol.sh
  fetches a pinned one). It is started here with an OTLP/HTTP receiver and its `file`
  exporter, which writes every batch it accepted as one line of OTLP/JSON, and the program
  is run against it four times: once sending protobuf (`http/protobuf`, what an exporter
  sends when it is told nothing), once sending JSON (`http/json`), and once more in each
  encoding told to send its metrics as deltas
  (`OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE`, `delta` and then `lowmemory`), new
  in 1.7.0: the sum and the histogram the Collector wrote out then say
  `AGGREGATION_TEMPORALITY_DELTA`. The spans and the metrics that
  are checked are then the ones the Collector decoded and wrote out, not the bytes the
  program sent: the metrics it took over OTLP go to a file of their own.
  The Collector is also given the metrics the program printed to scrape, with its
  `prometheus` receiver, from a port of this script: the text has to be one a Prometheus
  scraper reads, with the three metrics in it.

What is checked: the two requests are tries of one call (`amz-sdk-request`), are signed with
`traceparent` among the signed headers, and carry one `traceparent` and no other trace header;
the collector got two spans of one trace from the resource `blood-aws-example`, the span of
the program and under it the CLIENT span of the call, whose trace id and span id are the
ones the requests to SQS carried in `traceparent`, with the attributes the semantic
conventions name and one event a try; and the program printed the queues, what the collector
took, and the metrics of one call that needed two tries. Against the stand-in for a
collector, also that it was one export, posted as JSON to `/v1/traces`.

The sampling: the program asked for the rules once, in a request signed for `xray` that
carries no trace header and is not counted among its calls, and said that its trace was
recorded by the rule that names it. The metrics over OTLP: one export to `/v1/metrics` of
two metrics from the same resource, made by `blood-aws`: `aws_call_attempts_total`, a sum
that is cumulative and monotonic, with the value 2 for `SQS` `ListQueues`, and
`aws_call_duration_seconds`, a cumulative histogram in seconds that counted one call, with
one more bucket than it has bounds; and no `aws_call_errors_total`, since no call failed.

Each stand-in answers every connection on a thread of its own, so a client that keeps one
connection open and opens a second is answered on both, and gives a connection that says
nothing for REQUEST_TIMEOUT seconds up, so no thread is left reading from one.

The stand-ins are not the real thing, and the Collector is one program of many that take
OTLP: nothing here shows that Amazon SQS or AWS X-Ray accepts what the program sends, that
X-Ray answers as the stand-in does, or how a backend shows the spans and the metrics. The
stand-in is never asked for sampling targets (`POST /SamplingTargets`): the program ends
before a report is due, and that half of the sampler is tested with the test layer of the
generated client only. With `--collector` it does show that the OpenTelemetry Collector
accepts the exports of spans and of metrics, in both encodings, and reads out of them what
the library says it writes.

The exit status: 0, 1 when a check fails or the program or the Collector does, 2 for a wrong
command line. Python 3.8 or later, and nothing outside its standard library.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# How long the program may take, in seconds: it makes three requests and two exports.
PROGRAM_TIMEOUT = 120

# How long the Collector may take, in seconds: to listen once it is started, to write out
# what it accepted, to scrape the metrics, and to end once it is told to.
COLLECTOR_TIMEOUT = 30

# How long a stand-in waits on one connection, in seconds, for a request, for the rest of
# one, or for its answer to be taken.
REQUEST_TIMEOUT = 30


class Received:
    """What the two stand-ins were sent, in the order it came."""

    def __init__(self):
        self.lock = threading.Lock()
        self.aws = []
        self.xray = []
        self.otlp = []
        # What the stand-in a scraper reads from answers with: None until there is something.
        self.metrics = None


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

        def do_GET(self):
            # What a Prometheus scraper asks: the metrics the program printed, once it has.
            with received.lock:
                text = received.metrics
            out = (text or '').encode('utf-8')
            try:
                self.send_response(200 if kind == 'metrics' and text is not None else 404)
                self.send_header('content-type', 'text/plain; version=0.0.4; charset=utf-8')
                self.send_header('content-length', str(len(out)))
                self.end_headers()
                self.wfile.write(out)
            except OSError:
                self.close_connection = True

        def answer(self):
            body = self.rfile.read(int(self.headers.get('content-length', '0')))
            entry = {'path': self.path, 'headers': {k.lower(): v for k, v in self.headers.items()},
                     'names': [k.lower() for k in self.headers.keys()], 'body': body}
            if kind == 'aws' and self.path in ('/GetSamplingRules', '/SamplingTargets'):
                # AWS X-Ray, on the address every service of the program has here.
                with received.lock:
                    received.xray.append(entry)
                status, out = 200, json.dumps(SAMPLING_RULES).encode('utf-8')
                content_type = 'application/json'
                request_id = 'stand-in-xray'
            elif kind == 'aws':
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


def sampling_rule(name, priority, rate, reservoir, service):
    return {'SamplingRule': {
        'RuleName': name, 'RuleARN': 'arn:aws:xray:eu-west-1:000000000000:sampling-rule/' + name,
        'ResourceARN': '*', 'Priority': priority, 'FixedRate': rate, 'ReservoirSize': reservoir,
        'ServiceName': service, 'ServiceType': '*', 'Host': '*', 'HTTPMethod': '*', 'URLPath': '*',
        'Version': 1, 'Attributes': {}}, 'CreatedAt': 0, 'ModifiedAt': 1700000000}


# What the stand-in answers GetSamplingRules with, in the form of the X-Ray API: a rule for
# the program by the name of its service, which records every request and has no reservoir,
# and the rule every account has, which is tried last.
SAMPLING_RULES = {'SamplingRuleRecords': [
    sampling_rule('Default', 10000, 0.05, 1, '*'),
    sampling_rule('example-queues', 10, 1.0, 0, 'blood-aws-example'),
]}


def attributes(holder):
    """The attributes of a span or an event of OTLP/JSON, as a dict of their values."""
    out = {}
    for one in holder.get('attributes', []):
        value = one['value']
        out[one['key']] = value.get('stringValue', value.get('intValue', value.get('boolValue')))
    return out


def check(received, printed, documents=None):
    """The findings: one line for each thing that is not as it should be.

    `documents` are the OTLP/JSON documents a Collector wrote out; without them the spans
    are read from what the stand-in for a collector was posted."""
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

    # The sampling rules.
    xray = received.xray
    expect('one request to the stand-in for X-Ray, and there were %d' % len(xray), len(xray) == 1)
    for req in xray:
        headers = req['headers']
        expect('the request to X-Ray is GetSamplingRules, not %s' % req['path'], req['path'] == '/GetSamplingRules')
        expect('the request to X-Ray is signed for xray',
               '/eu-west-1/xray/aws4_request' in headers.get('authorization', ''))
        expect('the request to X-Ray is no call of the program: it carries no trace header',
               'traceparent' not in headers and 'x-amzn-trace-id' not in headers)
        try:
            expect('the request to X-Ray is a JSON object', isinstance(json.loads(req['body'] or b'{}'), dict))
        except ValueError:
            wrong.append('the request to X-Ray is not JSON that can be read')

    # The export.
    if documents is None:
        otlp = [post for post in received.otlp if post['path'] != '/v1/metrics']
        expect('one export to the stand-in for a collector, and there were %d' % len(otlp), len(otlp) == 1)
        documents = []
        for post in otlp:
            expect('the export is posted to /v1/traces', post['path'] == '/v1/traces')
            expect('the export is JSON', 'json' in post['headers'].get('content-type', ''))
            try:
                documents.append(json.loads(post['body']))
            except ValueError:
                wrong.append('the export is not JSON that can be read')
    spans = []
    for document in documents:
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
        events = [e for e in call.get('events', []) if e.get('name') == 'blood_aws.attempt']
        expect('one event a try, and there were %d' % len(events), len(events) == 2)
        if len(events) == 2:
            first, second = attributes(events[0]), attributes(events[1])
            expect('the first try is told as a 500 InternalFailure of request stand-in-1',
                   str(first.get('http.response.status_code')) == '500' and first.get('error.type') == 'InternalFailure'
                   and first.get('aws.request_id') == 'stand-in-1' and str(first.get('blood_aws.attempt.number')) == '1')
            expect('the second try is told as a 200 of request stand-in-2, the second request of its call',
                   str(second.get('http.response.status_code')) == '200' and 'error.type' not in second
                   and second.get('aws.request_id') == 'stand-in-2' and str(second.get('blood_aws.attempt.number')) == '2')

    # What the program printed.
    for line in ('sampling by 2 rules of AWS X-Ray', 'the trace is recorded, by the rule example-queues',
                 '2 SQS queues in eu-west-1', 'the collector took 2 spans', 'the collector took 2 metrics',
                 'aws_call_attempts_total{service="SQS",operation="ListQueues"} 2',
                 'aws_call_duration_seconds_count{service="SQS",operation="ListQueues",error_type=""} 1'):
        expect('the program prints the line: %s' % line, line in printed.splitlines())
    expect('the program counts no call that failed', 'aws_call_errors_total{' not in printed)
    return wrong


def series_of(documents, mine=lambda name: name.startswith('aws_call_')):
    """The metrics of OTLP/JSON documents whose name `mine` takes: the name of each, with
    the value of each of its series by its attributes. A histogram's value is how many
    calls it counted. The latest document wins."""
    out = {}
    for document in documents:
        for resource in document.get('resourceMetrics', []):
            for scope in resource.get('scopeMetrics', []):
                for metric in scope.get('metrics', []):
                    if not mine(metric.get('name', '')):
                        continue
                    series = {}
                    for kind in ('sum', 'gauge', 'histogram'):
                        for point in metric.get(kind, {}).get('dataPoints', []):
                            labels = tuple(sorted(attributes(point).items()))
                            series[labels] = float(point.get('count', point.get('asDouble', point.get('asInt', 0))))
                    out[metric['name']] = series
    return out


def check_otlp_metrics(documents, temporality=2):
    """The findings on the metrics that were sent over OTLP, as OTLP/JSON documents: what
    the stand-in for a collector was posted, or what the Collector took and wrote out. They
    are those of one call that needed two tries. `temporality` is the one the sum and the
    histogram have to say: 2 for cumulative, 1 for delta. The program exports once, so its
    deltas are what it counted since it started, the same numbers as its totals."""
    named = {1: 'delta', 2: 'cumulative'}[temporality]
    wrong = []

    def expect(what, ok):
        if not ok:
            wrong.append(what)

    metrics = {}
    for document in documents:
        for resource in document.get('resourceMetrics', []):
            expect('the resource of the metrics is the program',
                   attributes(resource.get('resource', {})).get('service.name') == 'blood-aws-example')
            for scope in resource.get('scopeMetrics', []):
                expect('the metrics are made by blood-aws, not %r' % scope.get('scope', {}).get('name'),
                       scope.get('scope', {}).get('name') == 'blood-aws')
                for metric in scope.get('metrics', []):
                    metrics[metric.get('name')] = metric
    expect('two metrics over OTLP, aws_call_attempts_total and aws_call_duration_seconds, and there were: %s'
           % ', '.join(sorted(str(name) for name in metrics)),
           sorted(metrics) == ['aws_call_attempts_total', 'aws_call_duration_seconds'])
    call = {'service': 'SQS', 'operation': 'ListQueues'}

    def times(point):
        try:
            start, now = int(point.get('startTimeUnixNano', 0)), int(point.get('timeUnixNano', 0))
        except ValueError:
            return False
        # Since 2020, and not from the future of the start.
        return 1577836800 * 10**9 < start <= now

    attempts = metrics.get('aws_call_attempts_total')
    if attempts is not None:
        total = attempts.get('sum')
        expect('aws_call_attempts_total is a sum', total is not None)
        total = total or {}
        expect('aws_call_attempts_total is %s and monotonic' % named,
               total.get('aggregationTemporality') == temporality and total.get('isMonotonic') is True)
        points = total.get('dataPoints', [])
        expect('aws_call_attempts_total has one series, and there were %d' % len(points), len(points) == 1)
        for point in points:
            expect('the tries are those of SQS ListQueues, not %r' % attributes(point), attributes(point) == call)
            expect('two tries were counted, not %r' % point.get('asDouble', point.get('asInt')),
                   float(point.get('asDouble', point.get('asInt', 0))) == 2.0)
            expect('the tries have a start and a time', times(point))
    duration = metrics.get('aws_call_duration_seconds')
    if duration is not None:
        histogram = duration.get('histogram')
        expect('aws_call_duration_seconds is a histogram', histogram is not None)
        histogram = histogram or {}
        expect('aws_call_duration_seconds is in seconds, not %r' % duration.get('unit'), duration.get('unit') == 's')
        expect('aws_call_duration_seconds is %s' % named, histogram.get('aggregationTemporality') == temporality)
        points = histogram.get('dataPoints', [])
        expect('aws_call_duration_seconds has one series, and there were %d' % len(points), len(points) == 1)
        for point in points:
            said = attributes(point)
            expect('the duration is that of SQS ListQueues without an error, not %r' % said,
                   said in (dict(call, error_type=''), call))
            expect('one call was timed, not %r' % point.get('count'), int(point.get('count', 0)) == 1)
            buckets = [int(count) for count in point.get('bucketCounts', [])]
            bounds = point.get('explicitBounds', [])
            expect('the histogram has one more bucket than bounds: %d and %d' % (len(buckets), len(bounds)),
                   len(bounds) > 0 and len(buckets) == len(bounds) + 1)
            expect('the buckets hold the one call', sum(buckets) == 1)
            expect('the bounds of the buckets go up', bounds == sorted(bounds))
            expect('the call took some time, and less than the program did',
                   0.0 < float(point.get('sum', 0)) < PROGRAM_TIMEOUT)
            expect('the duration has a start and a time', times(point))
    return wrong


def check_posted_metrics(received):
    """The findings on what the stand-in for a collector was posted at /v1/metrics."""
    posts = [post for post in received.otlp if post['path'] == '/v1/metrics']
    wrong = []
    if len(posts) != 1:
        wrong.append('one export of metrics to the stand-in for a collector, and there were %d' % len(posts))
    documents = []
    for post in posts:
        if 'json' not in post['headers'].get('content-type', ''):
            wrong.append('the export of metrics is JSON')
        try:
            documents.append(json.loads(post['body']))
        except ValueError:
            wrong.append('the export of metrics is not JSON that can be read')
    return wrong + check_otlp_metrics(documents)


def free_port():
    """A port of this machine nothing listens on now, for a program that takes one by number."""
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def run_program(program, aws_port, otlp_port, protocol, temporality=None):
    """Runs the program once, and gives its exit status and what it printed; None when it
    did not end in time. `temporality` is what the program is told to send its metrics as
    (`OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE`); None leaves the variable out."""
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
        'OTEL_EXPORTER_OTLP_PROTOCOL': protocol,
        'NO_PROXY': '127.0.0.1',
        'no_proxy': '127.0.0.1',
    })
    if temporality is not None:
        env['OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE'] = temporality
    try:
        ran = subprocess.run([program], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             timeout=PROGRAM_TIMEOUT, check=False)
    except subprocess.TimeoutExpired:
        sys.stderr.write('telemetry-stand-ins.py: the program did not end within %d seconds\n' % PROGRAM_TIMEOUT)
        return None
    printed = ran.stdout.decode('utf-8', 'replace')
    sys.stdout.write(printed)
    sys.stderr.write(ran.stderr.decode('utf-8', 'replace'))
    if ran.returncode != 0:
        sys.stderr.write('telemetry-stand-ins.py: the program ended with status %d\n' % ran.returncode)
        return None
    return printed


def serve(received, kind):
    """A stand-in of `kind` on a port the system picks, answering on threads of its own."""
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler(received, kind))
    # The threads of the connections end with the script, whatever they wait for.
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def report(wrong, ok):
    for what in wrong:
        sys.stderr.write('telemetry-stand-ins.py: not so: %s\n' % what)
    if wrong:
        return 1
    print(ok)
    return 0


def with_stand_in(program):
    """The program against the stand-in for SQS and the stand-in for a collector."""
    received = Received()
    servers = [serve(received, kind) for kind in ('aws', 'otlp')]
    try:
        printed = run_program(program, servers[0].server_address[1], servers[1].server_address[1], 'http/json')
    finally:
        for server in servers:
            server.shutdown()
    if printed is None:
        return 1
    return report(check(received, printed) + check_posted_metrics(received),
                  'ok: the sampling rules fetched once, 2 requests with the trace of their call, 1 export of '
                  '2 spans, 1 export of 2 metrics, and the metrics of 1 call printed')


# What the Collector is started with: it takes OTLP over HTTP on one port of this machine
# and writes every batch of spans it accepted to a file, one line of OTLP/JSON each, and
# every batch of metrics it accepted to a second; it scrapes one address every second and
# writes what it read to a third file the same way.
# It says nothing of itself on a port (`level: none`): this run opens the two it needs.
COLLECTOR_CONFIG = """receivers:
  otlp:
    protocols:
      http:
        endpoint: 127.0.0.1:%(otlp_port)d
  prometheus:
    config:
      scrape_configs:
        - job_name: blood-aws-example
          scrape_interval: 1s
          static_configs:
            - targets: ['127.0.0.1:%(metrics_port)d']
exporters:
  file/traces:
    path: %(traces)s
  file/metrics:
    path: %(metrics)s
  file/otlp_metrics:
    path: %(otlp_metrics)s
service:
  telemetry:
    metrics:
      level: none
  pipelines:
    traces:
      receivers: [otlp]
      exporters: [file/traces]
    metrics:
      receivers: [prometheus]
      exporters: [file/metrics]
    metrics/otlp:
      receivers: [otlp]
      exporters: [file/otlp_metrics]
"""


def lines_of(path):
    """The OTLP/JSON documents the Collector has written to `path` so far, whole lines only."""
    try:
        with open(path, 'rb') as file:
            text = file.read()
    except OSError:
        return []
    out = []
    for line in text.split(b'\n')[:-1]:
        try:
            out.append(json.loads(line))
        except ValueError:
            pass
    return out


def span_count(documents):
    return sum(len(scope.get('spans', [])) for document in documents
               for resource in document.get('resourceSpans', []) for scope in resource.get('scopeSpans', []))


def metric_count(documents):
    return sum(len(scope.get('metrics', [])) for document in documents
               for resource in document.get('resourceMetrics', []) for scope in resource.get('scopeMetrics', []))


def scraped(documents):
    """What the Collector read at the address it scrapes: the metrics of the program's, as
    `series_of` gives them."""
    return series_of(documents)


def check_scraped(seen):
    """The findings on the metrics the Collector scraped, for one call that needed two tries."""
    call = (('operation', 'ListQueues'), ('service', 'SQS'))
    wrong = []
    for name, labels, value in (('aws_call_attempts_total', call, 2.0),
                                ('aws_call_duration_seconds', (('error_type', ''),) + call, 1.0)):
        series = seen.get(name, {})
        # A Prometheus scraper drops a label whose value is empty: `error_type=""` is no label.
        found = series.get(labels, series.get(tuple(pair for pair in labels if pair[1] != '')))
        if found != value:
            wrong.append('the Collector scraped %s%s = %s, and it read: %r' % (name, dict(labels), value, series))
    if 'aws_call_errors_total' in seen:
        wrong.append('the Collector scraped aws_call_errors_total, and no call failed')
    return wrong


def with_collector(program, otelcol):
    """The program against the stand-in for SQS and the OpenTelemetry Collector `otelcol`."""
    received = Received()
    aws = serve(received, 'aws')
    metrics = serve(received, 'metrics')
    work = tempfile.mkdtemp(prefix='aws-telemetry-collector.')
    collector = None
    try:
        traces_file, metrics_file = os.path.join(work, 'traces.jsonl'), os.path.join(work, 'metrics.jsonl')
        otlp_metrics_file = os.path.join(work, 'otlp-metrics.jsonl')
        otlp_port = free_port()
        config = os.path.join(work, 'collector.yaml')
        with open(config, 'w', encoding='utf-8') as file:
            file.write(COLLECTOR_CONFIG % {'otlp_port': otlp_port, 'metrics_port': metrics.server_address[1],
                                           'traces': json.dumps(traces_file), 'metrics': json.dumps(metrics_file),
                                           'otlp_metrics': json.dumps(otlp_metrics_file)})
        log = open(os.path.join(work, 'collector.log'), 'wb')
        # The Collector reaches the two ports of this machine, and nothing through a proxy.
        env = {key: value for key, value in os.environ.items()
               if key.lower() not in ('http_proxy', 'https_proxy', 'all_proxy')}
        env.update({'NO_PROXY': '127.0.0.1', 'no_proxy': '127.0.0.1'})
        try:
            collector = subprocess.Popen([otelcol, '--config', config], stdout=log, stderr=log, env=env, cwd=work)
        except OSError as e:
            sys.stderr.write('telemetry-stand-ins.py: cannot start the Collector %s: %s\n' % (otelcol, e))
            return 1

        def collector_said():
            log.flush()
            with open(log.name, 'rb') as file:
                return file.read().decode('utf-8', 'replace')[-4000:]

        def wait_for(what, done):
            until = time.monotonic() + COLLECTOR_TIMEOUT
            while time.monotonic() < until:
                if done():
                    return True
                if collector.poll() is not None:
                    sys.stderr.write('telemetry-stand-ins.py: the Collector ended with status %d before %s. It said:\n%s\n'
                                     % (collector.returncode, what, collector_said()))
                    return False
                time.sleep(0.1)
            sys.stderr.write('telemetry-stand-ins.py: not within %d seconds: %s. The Collector said:\n%s\n'
                             % (COLLECTOR_TIMEOUT, what, collector_said()))
            return False

        def listens():
            try:
                socket.create_connection(('127.0.0.1', otlp_port), timeout=1).close()
                return True
            except OSError:
                return False

        if not wait_for('it listened for OTLP/HTTP on port %d' % otlp_port, listens):
            return 1
        version = subprocess.run([otelcol, '--version'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        print('the Collector: %s' % version.stdout.decode('utf-8', 'replace').strip())

        wrong = []
        taken = 0
        taken_metrics = 0
        printed = ''
        # The third run is told to send deltas: the sum and the histogram the Collector
        # wrote out then have to say so.
        for protocol, temporality in (('http/protobuf', None), ('http/json', None), ('http/protobuf', 'delta'),
                                      ('http/json', 'lowmemory')):
            run = protocol if temporality is None else '%s, %s' % (protocol, temporality)
            print('-- the program, sending %s' % run)
            with received.lock:
                received.aws = []
                received.xray = []
            printed = run_program(program, aws.server_address[1], otlp_port, protocol, temporality)
            if printed is None:
                return 1
            if not wait_for('the Collector wrote out the two spans it was sent as %s' % protocol,
                            lambda: span_count(lines_of(traces_file)[taken:]) >= 2):
                return 1
            documents = lines_of(traces_file)
            wrong.extend('%s: %s' % (run, what) for what in check(received, printed, documents[taken:]))
            taken = len(documents)
            if not wait_for('the Collector wrote out the two metrics it was sent as %s' % protocol,
                            lambda: metric_count(lines_of(otlp_metrics_file)[taken_metrics:]) >= 2):
                return 1
            documents = lines_of(otlp_metrics_file)
            wrong.extend('%s: %s' % (run, what)
                         for what in check_otlp_metrics(documents[taken_metrics:], 2 if temporality is None else 1))
            taken_metrics = len(documents)

        # The metrics of the last run, as the program printed them: everything from the first
        # `# HELP` on is the text format of Prometheus.
        text = printed[printed.find('# HELP'):] if '# HELP' in printed else ''
        if not text:
            wrong.append('the program printed no metrics for the Collector to scrape')
        else:
            with received.lock:
                received.metrics = text
            if wait_for('the Collector scraped the metrics the program printed',
                        lambda: 'aws_call_attempts_total' in scraped(lines_of(metrics_file))):
                wrong.extend(check_scraped(scraped(lines_of(metrics_file))))
            else:
                return 1
        return report(wrong, 'ok: with the OpenTelemetry Collector: 4 exports of 2 spans and 4 exports of 2 metrics, '
                             'as protobuf and as JSON, each with the trace of its call, taken and written out, '
                             '2 of them with the metrics as deltas, and the metrics of 1 call, scraped')
    finally:
        if collector is not None and collector.poll() is None:
            collector.terminate()
            try:
                collector.wait(timeout=COLLECTOR_TIMEOUT)
            except subprocess.TimeoutExpired:
                collector.kill()
                collector.wait()
        aws.shutdown()
        metrics.shutdown()
        shutil.rmtree(work, ignore_errors=True)


def main(argv):
    args = argv[1:]
    otelcol = None
    if len(args) >= 2 and args[0] == '--collector':
        otelcol = os.path.abspath(args[1])
        args = args[2:]
    if len(args) != 1 or args[0].startswith('-'):
        sys.stderr.write('usage: telemetry-stand-ins.py [--collector OTELCOL] PROGRAM\n')
        return 2
    program = os.path.abspath(args[0])
    if otelcol is None:
        return with_stand_in(program)
    return with_collector(program, otelcol)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
