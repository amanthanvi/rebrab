//
//  main.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AgentHookProtocol
import Darwin

// A hook may receive private input. A diagnostic on stdout or an exit status of 2
// can change the agent's response, even when the app is missing or hung.
signal(SIGPIPE, SIG_IGN)
signal(SIGALRM) { _ in _exit(0) }
var unblocked = sigset_t()
sigemptyset(&unblocked)
sigaddset(&unblocked, SIGALRM)
guard sigprocmask(SIG_UNBLOCK, &unblocked, nil) == 0 else { _exit(0) }
var watchdog = itimerval(it_interval: timeval(), it_value: timeval(tv_sec: 0, tv_usec: 300_000))
guard setitimer(ITIMER_REAL, &watchdog, nil) == 0 else { _exit(0) }
let null = open("/dev/null", O_WRONLY)
if null >= 0 {
    dup2(null, STDOUT_FILENO)
    dup2(null, STDERR_FILENO)
}

let invocation = HookInvocation(arguments: Array(CommandLine.arguments.dropFirst()))
let endpoint = invocation.flatMap { AgentSocket(owner: $0.owner) }
HookForwarder.forward(invocation, to: endpoint, input: STDIN_FILENO)
_exit(0)
