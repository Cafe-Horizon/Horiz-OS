#!/usr/bin/env python3
"""Bump the HorizOS patch version by one.

The single source of truth for the OS version is
[workspace.package] version in horiz-core/Cargo.toml. The member
packages in horiz-core/Cargo.lock that belong to this workspace
(horiz-*) carry the same version and are updated with it. Other
packages in Cargo.lock are never touched.

Outputs (stdout, and $GITHUB_OUTPUT when set):
  old_os_version, new_os_version, tag (v<new_os_version>)
"""

import os
import re
import sys

WORKSPACE_PACKAGES = {"horiz-auth", "horiz-init", "horiz-pkg", "horiz-sh", "horiz-utils"}


def main():
    cargo_toml = "horiz-core/Cargo.toml"
    cargo_lock = "horiz-core/Cargo.lock"

    text = open(cargo_toml, encoding="utf-8").read()
    m = re.search(
        r"(?ms)^\[workspace\.package\]\s*\n\s*version\s*=\s*\"(\d+)\.(\d+)\.(\d+)\"",
        text,
    )
    if not m:
        raise SystemExit("workspace.package version not found in %s" % cargo_toml)
    major, minor, patch = (int(g) for g in m.groups())
    old = "%d.%d.%d" % (major, minor, patch)
    new = "%d.%d.%d" % (major, minor, patch + 1)

    text = re.sub(
        r"(?ms)(^\[workspace\.package\]\s*\n\s*version\s*=\s*\")\d+\.\d+\.\d+(\")",
        r"\g<1>" + new + r"\g<2>",
        text,
        count=1,
    )
    with open(cargo_toml, "w", encoding="utf-8", newline="") as fh:
        fh.write(text)

    lock = open(cargo_lock, encoding="utf-8").read()
    parts = re.split(r"(?m)^(\[\[package\]\])$", lock)
    # parts: [head, sep, body, sep, body, ...]
    out = [parts[0]]
    for i in range(1, len(parts), 2):
        sep, body = parts[i], parts[i + 1]
        name_m = re.search(r'(?m)^name\s*=\s*"([^"]+)"', body)
        if name_m and name_m.group(1) in WORKSPACE_PACKAGES:
            body = re.sub(
                r'(?m)^(version\s*=\s*")' + re.escape(old) + r'(")',
                r"\g<1>" + new + r"\g<2>",
                body,
                count=1,
            )
        out.append(sep)
        out.append(body)
    with open(cargo_lock, "w", encoding="utf-8", newline="") as fh:
        fh.write("".join(out))

    outputs = {"old_os_version": old, "new_os_version": new, "tag": "v" + new}
    for k, v in outputs.items():
        print("%s=%s" % (k, v))
    gh = os.environ.get("GITHUB_OUTPUT")
    if gh:
        with open(gh, "a", encoding="utf-8") as fh:
            for k, v in outputs.items():
                fh.write("%s=%s\n" % (k, v))
    return 0


if __name__ == "__main__":
    sys.exit(main())
