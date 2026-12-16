#!/usr/bin/env python3
"""Annotate hosted test failures without publishing assertion text or local paths.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import json
from pathlib import Path
import re
import sys


def failure_locations(nodes, failed=False):
    for node in nodes:
        kind = node.get("nodeType")
        in_failure = node.get("result") == "Failed" if kind == "Test Case" else failed
        if kind == "Failure Message" and in_failure:
            source = node.get("sourceLocation") or {}
            path = source.get("filePath")
            line = source.get("lineNumber")
            if not isinstance(path, str) or type(line) is not int or line <= 0:
                continue
            # Only emit existing Swift test paths in this checkout. Restrict characters
            # before interpolating the path in a GitHub workflow command.
            file = Path(path)
            relative = file.relative_to(Path.cwd()) if file.is_relative_to(Path.cwd()) else file
            if (re.fullmatch(r"ThawTests/(?:[a-zA-Z0-9_+-]+/)*[a-zA-Z0-9_+-]+\.swift", str(relative))
                    and relative.is_file() and relative.resolve().is_relative_to(Path.cwd() / "ThawTests")):
                yield str(relative), line
        yield from failure_locations(node.get("children", []), in_failure)


if __name__ == "__main__":
    report = json.load(sys.stdin)
    for file, line in sorted(set(failure_locations(report["testNodes"]))):
        print(f"::error file={file},line={line}::Hosted test failed here.")
