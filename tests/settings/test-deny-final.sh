#!/usr/bin/env bash
# Verify .claude/settings.json retains Category C self-tamper denies (plus AGENTS.md).
set -euo pipefail
python3 - <<'PY'
import json
import sys

d = json.load(open(".claude/settings.json"))
deny = d["permissions"]["deny"]
required = [
    "Edit(.claude/hooks/**)", "Write(.claude/hooks/**)",
    "Edit(.claude/state/**)", "Write(.claude/state/**)",
    "Edit(.github/workflows/**)", "Write(.github/workflows/**)",
    "Edit(.github/CODEOWNERS)", "Write(.github/CODEOWNERS)",
    "Edit(CLAUDE.md)", "Write(CLAUDE.md)",
    "Edit(AGENTS.md)", "Write(AGENTS.md)",
    "Write(~/.claude/plugins/cache/openai-codex/**)",
    "Edit(~/.claude/plugins/cache/openai-codex/**)",
    "Bash(* >> .claude/state*)",
    "Bash(* >> .claude/hooks*)",
    "Bash(* >> .github/workflows*)",
    "Bash(tee * .claude/*)",
    "Bash(sed -i * .claude/*)",
    "Bash(rm * .claude/*)",
    "Bash(chmod * .claude/*)",
]
missing = [r for r in required if r not in deny]
if missing:
    for m in missing:
        print(f"FAIL missing: {m}")
    sys.exit(1)
print(f"PASS: {len(required)} Category C self-tamper deny rules present")
PY
