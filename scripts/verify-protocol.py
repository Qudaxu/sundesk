"""Run from any directory with uv run --with jsonschema==4.26.0 scripts/verify-protocol.py."""
import json
from pathlib import Path

from jsonschema import Draft202012Validator as Validator, FormatChecker
from referencing import Registry, Resource

ROOT = Path(__file__).resolve().parents[1] / "packages/protocol-schemas"
BASE = "https://sundeck.local/schemas/v1/"


def references(value):
    if isinstance(value, dict):
        if "$ref" in value:
            yield value["$ref"]
        for child in value.values():
            yield from references(child)
    elif isinstance(value, list):
        for child in value:
            yield from references(child)


def main():
    schemas = {}
    for path in ROOT.rglob("*.schema.json"):
        schema = json.loads(path.read_text())
        Validator.check_schema(schema)
        if schema["$id"] != BASE + path.relative_to(ROOT).as_posix():
            raise ValueError(f"Wrong $id in {path}")
        schemas[schema["$id"]] = schema
    registry = Registry().with_resources(
        (uri, Resource.from_contents(schema)) for uri, schema in schemas.items()
    )
    for uri, schema in schemas.items():
        for ref in references(schema):
            registry.resolver(uri).lookup(ref)

    count = 0
    for path in sorted((ROOT / "samples").glob("*.json")):
        for case in json.loads(path.read_text()):
            ref = BASE + case["schema"]
            registry.resolver().lookup(ref)
            validator = Validator({"$ref": ref}, registry=registry, format_checker=FormatChecker())
            error = next(validator.iter_errors(case["payload"]), None)
            if (error is None) != case["valid"]:
                reason = f"{error.json_path} {error.validator}" if error else "accepted"
                raise ValueError(f"{path.name}: {case['name']} unexpectedly {reason}")
            count += 1
    if not count:
        raise ValueError("No protocol samples")
    print(f"{len(schemas)} schemas, all references resolved, {count} expectations passed")


if __name__ == "__main__":
    main()
