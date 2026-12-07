#!/usr/bin/env python3
"""Detect the latest Linux kernel release in the current series and
update build_config.ini accordingly.

Primary source: https://www.kernel.org/releases.json (kernel.org)

Policy:
- Only point releases inside the current series (major.minor) are
  applied automatically.
- A newer series (for example 7.4 after 7.3) is never applied
  automatically. It is reported as series_change=true so the caller
  (the GitHub Actions workflow) can open an issue for a human
  decision. See docs/kernel-update.md.
- End-of-life entries (iseol=true in releases.json) are not applied.

Usage:
  update_kernel.py [--config build_config.ini]
                   [--releases-file PATH | --releases-url URL]
                   [--target-version X.Y.Z]

Outputs (stdout, and $GITHUB_OUTPUT when set):
  updated, old_version, new_version, series_change,
  latest_stable, series_candidate
Exit code is 0 in all detection outcomes; a non-zero exit means the
inputs themselves could not be read or parsed.
"""

import argparse
import json
import os
import re
import sys
import urllib.request

DEFAULT_URL = "https://www.kernel.org/releases.json"
VERSION_RE = re.compile(r"^(\d+)\.(\d+)(?:\.(\d+))?$")


def parse_version(text):
    m = VERSION_RE.match(text.strip())
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3) or 0))


def format_version(v):
    return "%d.%d.%d" % v


def read_current(config_path):
    text = open(config_path, encoding="utf-8").read()
    m = re.search(r"(?ms)^\[kernel\]\s*\n\s*version\s*=\s*(\S+)", text)
    if not m:
        raise SystemExit("version not found under [kernel] in %s" % config_path)
    return m.group(1), text


def load_releases(args):
    if args.releases_file:
        raw = open(args.releases_file, encoding="utf-8").read()
    else:
        req = urllib.request.Request(
            args.releases_url, headers={"User-Agent": "horiz-os-kernel-update"}
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read().decode("utf-8")
    return json.loads(raw)


def emit(outputs):
    for k, v in outputs.items():
        print("%s=%s" % (k, v))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            for k, v in outputs.items():
                fh.write("%s=%s\n" % (k, v))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default="build_config.ini")
    ap.add_argument("--releases-file")
    ap.add_argument("--releases-url", default=DEFAULT_URL)
    ap.add_argument("--target-version")
    args = ap.parse_args()

    current_text, config_text = read_current(args.config)
    current = parse_version(current_text)
    if current is None:
        raise SystemExit("unparseable current version: %s" % current_text)
    series = current[:2]

    data = load_releases(args)
    releases = data.get("releases", [])

    latest_stable = ""
    stable_entry = next(
        (r for r in releases if r.get("moniker") == "stable"), None
    )
    if stable_entry:
        latest_stable = stable_entry.get("version", "")

    # Candidates in the current series: point releases that are not EOL.
    candidates = []
    for r in releases:
        v = parse_version(str(r.get("version", "")))
        if v is None or v[:2] != series or r.get("iseol"):
            continue
        if r.get("moniker") in ("stable", "longterm"):
            candidates.append(v)
    latest_same = max(candidates) if candidates else None

    series_change = False
    series_candidate = ""
    if latest_stable:
        sv = parse_version(latest_stable)
        if sv is not None and sv[:2] != series:
            series_change = True
            series_candidate = latest_stable

    new = None
    if args.target_version:
        tv = parse_version(args.target_version)
        if tv is None:
            raise SystemExit("unparseable target version: %s" % args.target_version)
        if tv[:2] != series:
            series_change = True
            series_candidate = args.target_version
        elif tv > current:
            new = tv
    elif latest_same is not None and latest_same > current:
        new = latest_same

    outputs = {
        "updated": "false",
        "old_version": format_version(current),
        "new_version": format_version(current),
        "series_change": "true" if series_change else "false",
        "latest_stable": latest_stable,
        "series_candidate": series_candidate,
    }
    if new is not None:
        new_text = re.sub(
            r"(?m)^(\s*version\s*=\s*)\S+",
            r"\g<1>" + format_version(new),
            config_text,
            count=1,
        )
        with open(args.config, "w", encoding="utf-8", newline="") as fh:
            fh.write(new_text)
        outputs["updated"] = "true"
        outputs["new_version"] = format_version(new)
    emit(outputs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
