#!/usr/bin/env python3
"""Picks, for every service of AWS's models, one operation that asks for nothing.

    aws-proof/services/pick.py MODELS_DIR CLIENTS_DIR > aws-proof/services/table.tsv

MODELS_DIR is the `models` directory scripts/fetch-models.sh fetches, and CLIENTS_DIR what
`scripts/generate.sh --all --no-check MODELS_DIR CLIENTS_DIR` wrote from it. The table is
what the part `services` of the proof on AWS itself calls: aws-proof/parts/services.sh, and
docs/project/aws-proof.md. It is checked in, and `aws-proof/services/pick.py --check MODELS_DIR
CLIENTS_DIR` fails when the table in the repository is not what this script writes.

One line for each model, in the order of their names:

    call     SERVICE PACKAGE LAYER PROTOCOL OPERATION FUNCTION INPUT
    without  SERVICE PACKAGE LAYER PROTOCOL -         -        REASON

SERVICE is the directory of the model, PACKAGE that of the generated client (`aws.PACKAGE`),
LAYER the name of its service (`aws.PACKAGE.LAYER.Live`), FUNCTION the generated function of
the operation and INPUT the type it takes, `-` for a function that takes none.

The operation is picked by rule, so that the table is the same on every machine:

  - its name begins with List, Describe or Get, in that order of preference, and among
    those of one beginning the shortest name wins, then the first in the alphabet;
  - no member of its input is required, so the call is the same for every account;
  - it is signed with Signature Version 4 (an operation the model leaves unsigned, or lets
    go unsigned, proves nothing about a signature), is not deprecated, and neither takes
    nor answers with a stream;
  - it is not in NOT_THESE below, which says why for each.

Nothing here reads anything but the two directories, and nothing is run.
"""
import json
import os
import re
import sys

PREFIXES = ("List", "Describe", "Get")

# Operations that fit the rule and are not called, each with its reason.
NOT_THESE = {
    # They answer with credentials or a secret. The role may do none of them, and the
    # program prints no output of a call; they are left out all the same.
    ("sts", "GetSessionToken"): "answers with credentials",
    ("ecr", "GetAuthorizationToken"): "answers with a token",
    ("ecr-public", "GetAuthorizationToken"): "answers with a token",
    ("secrets-manager", "GetRandomPassword"): "answers with a password",
    ("codeartifact", "GetAuthorizationToken"): "answers with a token",
}


def newest_model(models, service):
    found = None
    base = os.path.join(models, service, "service")
    for version in sorted(os.listdir(base)):
        candidate = os.path.join(base, version, "%s-%s.json" % (service, version))
        if os.path.isfile(candidate):
            found = candidate
    return found


def service_shape(shapes):
    for name in sorted(shapes):
        if shapes[name].get("type") == "service":
            return name, shapes[name]
    return None, None


def operations_of(shapes, service):
    """The ids of the operations of the service: its own and those of its resources."""
    seen = []
    done = set()

    def add(target):
        if target not in seen:
            seen.append(target)

    def walk(shape):
        for ref in shape.get("operations", []):
            add(ref["target"])
        for ref in shape.get("collectionOperations", []):
            add(ref["target"])
        for key in ("create", "put", "read", "update", "delete", "list"):
            if key in shape:
                add(shape[key]["target"])
        for ref in shape.get("resources", []):
            if ref["target"] in done:
                continue
            done.add(ref["target"])
            walk(shapes[ref["target"]])

    walk(service)
    return seen


def has_stream(shapes, structure_id):
    if structure_id is None or structure_id == "smithy.api#Unit":
        return False
    for member in shapes[structure_id].get("members", {}).values():
        target = shapes.get(member["target"], {})
        if "smithy.api#streaming" in target.get("traits", {}):
            return True
    return False


def required_members(shapes, structure_id):
    if structure_id is None or structure_id == "smithy.api#Unit":
        return []
    members = shapes[structure_id].get("members", {})
    return sorted(name for name, member in members.items() if "smithy.api#required" in member.get("traits", {}))


def signed(service_traits, operation_traits):
    """Whether the operation is signed with Signature Version 4, and has to be."""
    if "aws.auth#sigv4" not in service_traits:
        return False
    if "smithy.api#optionalAuth" in operation_traits:
        return False
    if "aws.auth#unsignedPayload" in operation_traits:
        return False
    auth = operation_traits.get("smithy.api#auth")
    if auth is None:
        auth = service_traits.get("smithy.api#auth")
    if auth is None:
        return True
    # The first scheme of the list is the one a client uses when it can.
    return len(auth) > 0 and auth[0] == "aws.auth#sigv4"


def generated(clients, package):
    """What the generator wrote for the package: its layer, its protocol, and for each
    operation of the model the function and the type of its input."""
    path = os.path.join(clients, "aws", package, "service.blood")
    with open(path, encoding="utf-8") as file:
        text = file.read()
    layer = re.search(r"^pub shareable service (\w+) \{", text, re.M).group(1)
    functions = {}
    if "@aws.api(" in text:
        # The attribute is on one line, or on several for a service with many headers.
        api = text[text.index("@aws.api("):text.index("pub shareable service ")]
        declared = re.finditer(r'^    @aws\.op\(name: "([^"]+)"[^\n]*\n    fn (\S+?)\(([^)]*)\)( -> (\S+))?', text, re.M)
        found = [(m.group(1), m.group(2), m.group(3), m.group(5)) for m in declared]
    else:
        # A service too large for `@derive(aws.Client)`: the generator writes its layer
        # out, and the name of an operation is in the call each function makes.
        api = re.search(r"^    aws\.Api \{.*$", text, re.M).group(0)
        written = re.finditer(
            r'^    fn (\S+?)\(([^)]*)\)( -> (\S+))? fails \{ aws\.Error \} \{\n'
            r'        aws\.internal\.\w+(?:<[^\n(]*>)?\(\w+\.api\(\), (?:aws\.RestOp \{ name: )?"([^"]+)"', text, re.M)
        found = [(m.group(5), m.group(1), m.group(2), m.group(4)) for m in written]
    protocol = re.search(r'protocol: "([^"]*)"', api).group(1)
    for operation, function, parameters, answer in found:
        input_type = "-"
        if parameters:
            input_type = re.match(r"input: (\w+)", parameters).group(1)
        # The first function of an operation is the plain one: `_stream` and `_upload`
        # come after it.
        functions.setdefault(operation, (function, input_type, answer or ""))
    return layer, protocol, functions


def pick(models, clients, service):
    package = service.replace("-", "")
    with open(newest_model(models, service), encoding="utf-8") as file:
        shapes = json.load(file)["shapes"]
    _, shape = service_shape(shapes)
    traits = shape.get("traits", {})
    layer, protocol, functions = generated(clients, package)
    if "aws.auth#sigv4" not in traits:
        return ("without", service, package, layer, protocol, "-", "-", "the service is not signed with Signature Version 4")
    candidates = []
    for target in operations_of(shapes, shape):
        operation = shapes[target]
        name = target.split("#", 1)[1]
        rank = next((i for i, prefix in enumerate(PREFIXES) if name.startswith(prefix)), None)
        if rank is None or name not in functions:
            continue
        if (service, name) in NOT_THESE:
            continue
        operation_traits = operation.get("traits", {})
        if "smithy.api#deprecated" in operation_traits or not signed(traits, operation_traits):
            continue
        input_id = operation.get("input", {}).get("target")
        output_id = operation.get("output", {}).get("target")
        if required_members(shapes, input_id) or has_stream(shapes, input_id) or has_stream(shapes, output_id):
            continue
        function, input_type, answer = functions[name]
        # A generated function that answers with a stream is none of these.
        if answer.startswith("aws."):
            continue
        candidates.append((rank, len(name), name, function, input_type))
    if not candidates:
        return ("without", service, package, layer, protocol, "-", "-", "no operation that begins with List, Describe or Get asks for nothing")
    _, _, name, function, input_type = min(candidates)
    return ("call", service, package, layer, protocol, name, function, input_type)


def table(models, clients):
    lines = []
    for service in sorted(os.listdir(models)):
        if not os.path.isdir(os.path.join(models, service)):
            continue
        lines.append("\t".join(pick(models, clients, service)))
    return "\n".join(lines) + "\n"


def main(argv):
    check = len(argv) > 1 and argv[1] == "--check"
    if check:
        argv = argv[:1] + argv[2:]
    if len(argv) != 3:
        sys.stderr.write("usage: pick.py [--check] MODELS_DIR CLIENTS_DIR\n")
        return 2
    text = table(argv[1], argv[2])
    if not check:
        sys.stdout.write(text)
        return 0
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "table.tsv")
    with open(here, encoding="utf-8") as file:
        if file.read() == text:
            return 0
    sys.stderr.write("pick.py: aws-proof/services/table.tsv is not what the models and the generator give: write it again\n")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
