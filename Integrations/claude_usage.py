#!/usr/bin/env python3
"""Claude Code statusLine command. Displays model and exports available rate limits."""
import json, os, pathlib, sys, time
try:
    data = json.load(sys.stdin)
    root = pathlib.Path.home() / "Library/Application Support/MacScope/Usage"
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    for key, label in [("five_hour", "5 hour"), ("seven_day", "Weekly")]:
        limit = (data.get("rate_limits") or {}).get(key) or {}
        if isinstance(limit.get("used_percentage"), (int, float)):
            reset = limit.get("resets_at")
            item = {"provider": "Claude", "window": label, "percent": limit["used_percentage"],
                    "updated": time.time() - 978307200}
            if isinstance(reset, (int, float)): item["resets"] = reset - 978307200
            tmp = root / (key + ".tmp")
            tmp.write_text(json.dumps(item)); os.chmod(tmp, 0o600); tmp.replace(root / (key + ".json"))
    print((data.get("model") or {}).get("display_name", "Claude"))
except Exception: print("Claude")
