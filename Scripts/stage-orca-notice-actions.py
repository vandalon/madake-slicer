#!/usr/bin/env python3
"""Stage Orca's numeric button IDs without vendor notice text or artwork."""

import json
import re
import sys
from pathlib import Path

source, destination = map(Path, sys.argv[1:])
tables = {}
for file in sorted(source.glob("hms_action_*.json")):
    prefix = file.stem.removeprefix("hms_action_").upper()
    if not re.fullmatch(r"[A-Z0-9]{3}", prefix):
        continue
    actions = {}
    for row in json.loads(file.read_text(encoding="utf-8"))["data"]:
        code = str(row.get("ecode", "")).upper()
        if not re.fullmatch(r"[0-9A-F]{8}(?:[0-9A-F]{8})?", code):
            continue
        if str(row.get("device", "")).upper() not in (prefix, "DEFAULT"):
            continue
        buttons = [button for button in row.get("actions", []) if type(button) is int]
        actions.setdefault(code, list(dict.fromkeys(buttons)))
    tables[prefix] = actions

if not any(tables.values()):
    raise SystemExit(f"No Orca notice actions found in {source}")

destination.parent.mkdir(parents=True, exist_ok=True)
destination.write_text(json.dumps(tables, separators=(",", ":"), sort_keys=True) + "\n", encoding="utf-8")
