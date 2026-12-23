#!/usr/bin/env python3
"""Export Claude Code's reported limits and preserve an existing status line."""
import argparse
import json
import math
import os
import pathlib
import subprocess
import sys
import tempfile
import time

APPLE_EPOCH = 978307200


def number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def write_usage(data, root):
    limits = data.get("rate_limits")
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    # Record only whether the status line ran and supplied limits.
    status = {"updated": time.time(), "hasLimits": isinstance(limits, dict) and any(
        isinstance(limits.get(key), dict) and number(limits[key].get("used_percentage"))
        for key in ("five_hour", "seven_day", "spend_limit"))}
    name = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=root, prefix=".claude-status-", delete=False) as file:
            name = file.name
            json.dump(status, file)
        os.replace(name, root / "claude-status.json")
    finally:
        if name and os.path.exists(name):
            os.unlink(name)
    if not isinstance(limits, dict):
        return
    for key, label in (("five_hour", "5 hour"), ("seven_day", "Weekly"), ("spend_limit", "Spend")):
        window = limits.get(key)
        if not isinstance(window, dict):
            continue
        percent = window.get("used_percentage")
        if not number(percent) or percent < 0 or percent > 100000:
            continue
        item = {"provider": "Claude", "window": label, "percent": percent,
                "updated": time.time() - APPLE_EPOCH}
        reset = window.get("resets_at")
        if number(reset) and reset > APPLE_EPOCH:
            item["resets"] = reset - APPLE_EPOCH
        name = None
        try:
            with tempfile.NamedTemporaryFile(mode="w", dir=root, prefix=".claude-", delete=False) as file:
                name = file.name
                json.dump(item, file, allow_nan=False)
            os.replace(name, root / ("claude-" + key + ".json"))
        finally:
            if name and os.path.exists(name):
                os.unlink(name)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--previous", type=pathlib.Path)
    args = parser.parse_args()
    raw = sys.stdin.buffer.read(2 * 1024 * 1024)
    data = {}
    try:
        value = json.loads(raw)
        if isinstance(value, dict):
            data = value
        write_usage(data, pathlib.Path.home() / "Library/Application Support/MacScope/Usage")
    except (OSError, ValueError, TypeError):
        pass

    # Keep an existing user status line working with its original input.
    if args.previous:
        try:
            previous = json.loads(args.previous.read_text()).get("originalStatusLine")
            command = previous.get("command") if isinstance(previous, dict) else None
            if isinstance(command, str) and command:
                result = subprocess.run(command, shell=True, input=raw, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, timeout=4, check=False)
                if result.returncode == 0 and result.stdout:
                    sys.stdout.buffer.write(result.stdout)
                    return
        except (OSError, ValueError, subprocess.TimeoutExpired):
            pass
    model = data.get("model")
    print(model.get("display_name", "Claude") if isinstance(model, dict) else "Claude")


if __name__ == "__main__":
    main()
