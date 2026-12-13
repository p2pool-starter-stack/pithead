import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TYPES = {
    "object": dict,
    "array": list,
    "string": str,
    "boolean": bool,
    "integer": int,
}


def check_schema(value, schema, path, errors):
    expected = schema.get("type")
    if expected:
        ok = isinstance(value, TYPES[expected])
        if expected == "integer" and isinstance(value, bool):
            ok = False
        if not ok:
            errors.append(f"{path}: must be {expected}")
            return
    if "enum" in schema and value not in schema["enum"]:
        errors.append(f"{path}: {value!r} is not one of {schema['enum']}")
    if "pattern" in schema and not re.fullmatch(schema["pattern"], value):
        errors.append(f"{path}: {value!r} does not match {schema['pattern']}")
    if "minimum" in schema and value < schema["minimum"]:
        errors.append(f"{path}: must be at least {schema['minimum']}")
    if isinstance(value, dict):
        for key in schema.get("required", []):
            if key not in value:
                errors.append(f"{path}: missing {key}")
        props = schema.get("properties", {})
        for key, item in value.items():
            if key in props:
                check_schema(item, props[key], f"{path}.{key}", errors)
            elif schema.get("additionalProperties") is False:
                errors.append(f"{path}: {key} is not allowed")
    if isinstance(value, list):
        if len(value) < schema.get("minItems", 0):
            errors.append(f"{path}: needs at least {schema['minItems']} items")
        if schema.get("uniqueItems") and len({json.dumps(v) for v in value}) != len(value):
            errors.append(f"{path}: items must be unique")
        for index, item in enumerate(value):
            if "items" in schema:
                check_schema(item, schema["items"], f"{path}[{index}]", errors)


def check_gates(gates, errors):
    for gate in gates:
        if "tier4-kvm" in gate["suites"]:
            for key in ("phases", "timeout_minutes"):
                if key not in gate:
                    errors.append(f"gate {gate['name']} runs tier4-kvm and needs {key}")
    names = [g["name"] for g in gates]
    for name in {n for n in names if names.count(n) > 1}:
        errors.append(f"duplicate gate name {name}")
    after = {g["name"]: g.get("after", []) for g in gates}
    for name, deps in after.items():
        for dep in deps:
            if dep == name:
                errors.append(f"gate {name} waits on itself")
            elif dep not in after:
                errors.append(f"gate {name} waits on unknown gate {dep}")
    state = {}

    def visit(name):
        if state.get(name) == 2:
            return
        if state.get(name) == 1:
            errors.append(f"gate {name} is in an after cycle")
            return
        state[name] = 1
        for dep in after.get(name, []):
            if dep in after and dep != name:
                visit(dep)
        state[name] = 2

    for name in after:
        visit(name)


def validate(document, schema):
    errors = []
    check_schema(document, schema, "$", errors)
    if not errors:
        check_gates(document["gates"], errors)
    return errors


def main(argv):
    gates = Path(argv[1]) if len(argv) > 1 else HERE / "gates.json"
    schema = Path(argv[2]) if len(argv) > 2 else HERE / "gates.schema.json"
    try:
        errors = validate(json.loads(gates.read_text()), json.loads(schema.read_text()))
    except (OSError, ValueError) as exc:
        errors = [str(exc)]
    for error in errors:
        print(f"validate-gates: {error}", file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
