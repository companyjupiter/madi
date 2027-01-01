"""Results pinned in design/parity/*.json for the shared behavior checks.

They were taken from the SwiftUI app while it was the reference; its last version
is in commit be03c97. A failing check means that behavior changed. Fix the code,
or, when the change is intended, pin the new result with --write-reference and say
why in the commit.
"""
import json


def check(report, reference, write=False):
    """Compare every value of `report` with the pinned one, or pin it."""
    if write:
        reference.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    pinned = json.loads(reference.read_text(encoding='utf-8'))
    changed = {key: dict(pinned=pinned.get(key), now=value)
               for key, value in report.items() if pinned.get(key) != value}
    if changed:
        raise SystemExit(f'{reference.name}: behavior changed\n{json.dumps(changed, ensure_ascii=False, indent=2)}')
