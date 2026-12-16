#!/usr/bin/env python3
"""Check CI annotations against the Xcode 27 test tree format.

Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
"""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

REPORT = Path(__file__).resolve().parents[1] / "report-test-locations.py"


def issue(file, line):
    return {"nodeType": "Failure Message", "name": "private value",
            "sourceLocation": {"filePath": str(file), "lineNumber": line}}


with TemporaryDirectory() as directory:
    root = Path(directory).resolve()
    relative = Path("ThawTests/Bar/Item+Order.swift")
    test = root / relative
    test.parent.mkdir(parents=True)
    test.touch()
    outside = root / "Outside.swift"
    outside.touch()
    link = test.with_name("Linked.swift")
    link.symlink_to(outside)
    unsafe = test.with_name("Item%0A.swift")
    unsafe.touch()
    failures = [
        issue(test, 12), issue(relative, 12), issue(test, 14), issue(test, 0), issue(test, "8"),
        issue("ThawTests/../Outside.swift", 10), issue(outside, 2), issue(link, 3), issue(unsafe, 7),
        issue(root / "ThawTests/Absent.swift", 8), {"nodeType": "Failure Message"},
    ]
    data = {"testNodes": [{"nodeType": "Test Plan", "result": "Failed", "children": [
        {"nodeType": "Test Case", "result": "Failed", "children": [{"nodeType": "Arguments", "children": failures}]},
        {"nodeType": "Test Case", "result": "Expected Failure", "children": [issue(test, 15)]},
    ]}]}
    output = subprocess.check_output([sys.executable, REPORT], cwd=root, input=json.dumps(data), text=True)
    expected = "".join(f"::error file={relative},line={i}::Hosted test failed here.\n" for i in (12, 14))
    if output != expected:
        sys.exit("Unexpected failure annotations")
    print("Test location and diagnostic privacy checks passed.")
