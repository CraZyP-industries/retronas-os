#!/usr/bin/env python3
"""Validate a starter bundle JSON file against profiles/schema.json (no external deps)."""
import json
import re
import sys


def fail(msg):
    print(msg, file=sys.stderr)
    sys.exit(1)


def main():
    if len(sys.argv) != 3:
        fail("usage: validate_profiles.py SCHEMA PROFILE")
    with open(sys.argv[1], encoding="utf-8") as fh:
        schema = json.load(fh)
    with open(sys.argv[2], encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        fail("profile is not an object")
    props = schema["properties"]
    for key in schema["required"]:
        if key not in data:
            fail(f"missing required key: {key}")
    if not schema.get("additionalProperties", True):
        for key in data:
            if key not in props:
                fail(f"unexpected key: {key}")
    types = {"string": str, "boolean": bool, "array": list}
    for key, spec in props.items():
        if key not in data:
            continue
        want = types[spec["type"]]
        if not isinstance(data[key], want) or (want is not bool and isinstance(data[key], bool)):
            fail(f"{key} has wrong type")
        if spec["type"] == "string":
            if len(data[key]) < spec.get("minLength", 0):
                fail(f"{key} is too short")
            if "pattern" in spec and not re.search(spec["pattern"], data[key]):
                fail(f"{key} does not match {spec['pattern']}")
        if spec["type"] == "array":
            items = data[key]
            if spec.get("uniqueItems") and len(items) != len(set(items)):
                fail(f"{key} has duplicates")
            ipat = spec.get("items", {}).get("pattern")
            for item in items:
                if not isinstance(item, str):
                    fail(f"{key} item is not a string")
                if ipat and not re.search(ipat, item):
                    fail(f"{key} item {item!r} does not match {ipat}")
    print("ok")


if __name__ == "__main__":
    main()
