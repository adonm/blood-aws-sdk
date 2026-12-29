#!/usr/bin/env python3
"""Writes the calls of one shard of the part `services`, as a file of Blood.

    aws-proof/services/calls.py TABLE K N > calls.blood

TABLE is aws-proof/services/table.tsv. Shard K of N holds every Nth of its calls, starting at
the Kth: `calls.py TABLE 1 1` holds them all. The file defines `proof.services.calls`, which
aws-proof/services/services.blood runs, and one function for each call: the generated client is
provided for that call alone, and is asked for the operation with an input that says
nothing.

    aws-proof/services/calls.py --packages TABLE K N

prints the packages of the shard instead, one a line: the clients its program depends on.
"""
import sys


def shard(table, k, n):
    picked = []
    seen = 0
    with open(table, encoding="utf-8") as file:
        for line in file:
            fields = line.rstrip("\n").split("\t")
            if fields[0] != "call":
                continue
            if seen % n == k - 1:
                picked.append(fields[1:])
            seen += 1
    return picked


def blood(calls):
    out = [
        "// Written by aws-proof/services/calls.py from aws-proof/services/table.tsv. Do not edit.",
        "namespace proof.services",
        "",
    ]
    for service, package, layer, protocol, operation, function, input_type in calls:
        client = "aws.%s.%s" % (package, layer)
        argument = "" if input_type == "-" else "aws.%s.%s {}" % (package, input_type)
        out += [
            "priv fn call_%s() needs { aws.Call } fails { aws.Error } {" % package,
            "    provide { %s.Live } {" % client,
            "        let _ = %s.%s(%s)?" % (client, function, argument),
            "    }",
            "}",
            "",
        ]
    out += [
        "/// Every call of this shard, or those of the services `only` names.",
        "pub fn calls(mut tally: Tally, only: Vec<str>) needs { aws.Call, proof.Sent, std.sys.Stdio } {",
    ]
    for service, package, layer, protocol, operation, function, input_type in calls:
        out += [
            '    if wanted(only, "%s") {' % service,
            "        let before = proof.Sent.count()",
            '        told(mut tally, Call { service: "%s", protocol: "%s", operation: "%s" }, before, try call_%s())'
            % (service, protocol, operation, package),
            "    }",
        ]
    out += ["}", ""]
    return "\n".join(out)


def main(argv):
    packages = len(argv) > 1 and argv[1] == "--packages"
    if packages:
        argv = argv[:1] + argv[2:]
    if len(argv) != 4 or not argv[2].isdigit() or not argv[3].isdigit():
        sys.stderr.write("usage: calls.py [--packages] TABLE K N\n")
        return 2
    k, n = int(argv[2]), int(argv[3])
    if not 1 <= k <= n:
        sys.stderr.write("calls.py: shard %d of %d\n" % (k, n))
        return 2
    calls = shard(argv[1], k, n)
    if not calls:
        sys.stderr.write("calls.py: shard %d of %d of %s holds no call\n" % (k, n, argv[1]))
        return 1
    if packages:
        sys.stdout.write("".join(call[1] + "\n" for call in calls))
    else:
        sys.stdout.write(blood(calls))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
