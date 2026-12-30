#!/usr/bin/env python3
"""aws-proof/role.yaml as JSON without a space to spare, on standard output.

`aws cloudformation deploy` takes a template of 51,200 bytes at most unless it is given a
bucket, and the template, which is mostly comments and indentation, is larger. This reads
the YAML on standard input and writes the same template as compact JSON, which is what the
commands of aws-proof/README.md and the workflow that updates the stack deploy.

It needs cfn-flip (`pip install --require-hashes -r aws-proof/requirements.txt`, which has
the version and the SHA-256 of it and of what it depends on), which knows the short forms of CloudFormation
(!Sub, !Ref, !GetAtt, !If) that a plain YAML reader refuses.

    python3 aws-proof/compact.py < aws-proof/role.yaml > role.json
"""
import json
import sys

from cfn_flip import to_json

LIMIT = 51200


def main() -> int:
    compact = json.dumps(json.loads(to_json(sys.stdin.read())), separators=(",", ":"))
    size = len(compact.encode("utf-8"))
    if size > LIMIT:
        print(f"compact.py: the template is {size} bytes as compact JSON, and CloudFormation takes {LIMIT}", file=sys.stderr)
        return 1
    sys.stdout.write(compact)
    print(f"compact.py: {size} bytes of {LIMIT}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
