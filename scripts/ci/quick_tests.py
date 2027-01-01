"""Resolve Quick CI filters from SwiftPM's actual reverse dependency graph."""
import json
import re
import sys


def test_filter(package, names):
    targets = {t["name"]: t for t in package["targets"]}
    affected = set(names.split())
    if not affected or not affected <= targets.keys() or len(targets) != len(package["targets"]):
        return ""
    # Do not discard platform-conditional edges. Additional tests are safe.
    while True:
        before = len(affected)
        for name, target in targets.items():
            for edge in target["dependencies"]:
                if set(edge) == {"product"}:
                    continue
                if set(edge) not in ({"byName"}, {"target"}):
                    return ""
                dep = next(iter(edge.values()))[0]
                if dep not in targets:
                    return ""
                if dep in affected:
                    affected.add(name)
        if len(affected) == before:
            break
    tests = sorted(name for name in affected if targets[name]["type"] == "test")
    if not tests or not all(re.fullmatch(r"OpenTodo[A-Za-z0-9]+Tests", name) for name in tests):
        return ""
    return "|".join(tests)


if __name__ == "__main__":
    try:
        print(test_filter(json.load(sys.stdin), sys.argv[1]))
    except (ValueError, KeyError, TypeError, IndexError):
        print("Unrecognized package graph. Running all tests.", file=sys.stderr)
