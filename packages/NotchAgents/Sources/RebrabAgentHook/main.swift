//
//  main.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

// The agents run this helper from their hooks, so it must never block or change a turn:
// it reads nothing, writes nothing to stdout and exits 0 at once. S9 replaces it with
// the allowlisted forwarder (ADR 0016 §3b), which keeps the same fail-open rule.

import Foundation

exit(0)
