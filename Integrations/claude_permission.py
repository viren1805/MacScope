#!/usr/bin/env python3
"""Claude Code PermissionRequest hook. No decision on timeout; Claude retains its prompt."""
import json, os, pathlib, sys, time, uuid
root = pathlib.Path.home() / "Library/Application Support/MacScope/Requests"
try:
    event = json.load(sys.stdin)
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    ident = str(uuid.uuid4()).upper()
    request = root / (ident + ".json")
    decision = root / (ident + ".decision")
    detail = json.dumps(event.get("tool_input", {}), indent=2, ensure_ascii=False)
    if len(detail) > 12000:
        print("{}"); sys.exit(0)
    item = {"id": ident, "provider": "Claude Code", "title": "Use " + str(event.get("tool_name", "tool")),
            "detail": detail, "created": time.time() - 978307200}
    tmp = root / (ident + ".tmp")
    tmp.write_text(json.dumps(item)); os.chmod(tmp, 0o600); tmp.replace(request)
    try:
        end = time.monotonic() + 80
        while time.monotonic() < end:
            if decision.exists():
                allow = json.loads(decision.read_text()).get("allow") is True
                print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                    "decision": {"behavior": "allow" if allow else "deny"}}}))
                break
            time.sleep(.2)
        else: print("{}")
    finally:
        request.unlink(missing_ok=True); decision.unlink(missing_ok=True)
except Exception:
    print("{}")
