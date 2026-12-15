// proc-rusage.c
// Project: Rebrab
//
// Copyright (C) 2026 Rebrab contributors
// Licensed under the GNU GPLv3
//
// Prints one line per pid: the pid, its interrupt wakeups and its package-idle wakeups, both
// cumulative since the process started. A pid that can't be read prints "<pid> err". Exits 1
// when no pid could be read. Used by notch-idle.py; see docs/BENCHMARKS.md, "Notch suite
// energy budgets".

#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>

int main(int argc, char **argv) {
    int read = 0;
    for (int i = 1; i < argc; i++) {
        int pid = atoi(argv[i]);
        struct rusage_info_v4 info;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) {
            printf("%d err\n", pid);
            continue;
        }
        printf("%d %llu %llu\n", pid, info.ri_interrupt_wkups, info.ri_pkg_idle_wkups);
        read++;
    }
    return read > 0 ? 0 : 1;
}
