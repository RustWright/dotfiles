#!/usr/bin/env python3
"""PreToolUse guard: refuse a build when the WSL host disk is nearly out of room.

The WSL disk is an ext4.vhdx file on the Windows C: drive. When C: fills, the VM's
writes stall and the whole WSL hangs until Windows restarts (2026-11-27, a clippy run).
Nothing inside Linux reports it: df / shows the vhdx's 1 TB ceiling, not real space.

Real room = free space on C: + slack inside the vhdx (file length minus what ext4 uses).
That sum does not change when the vhdx is compacted, so one threshold covers both states.
C: free needs its own floor too: a build's memory pressure grows the Windows pagefile on C:
(1.6 GB in one clippy run), which the vhdx slack cannot absorb.
Off WSL (no /mnt/c) the guard does nothing. Override with DISK_GUARD_MIN_GB / DISK_GUARD_C_MIN_GB.
"""

import glob
import json
import os
import re
import sys

MIN_GB = float(os.environ.get("DISK_GUARD_MIN_GB", "15"))
C_MIN_GB = float(os.environ.get("DISK_GUARD_C_MIN_GB", "5"))
GiB = 1024**3

# Commands that write build output. fmt, metadata, tree and --version are left alone.
BUILD = re.compile(
    r"(?:^|[\s;&|(/=])(?:cargo(?:\s+\+\S+)?\s+(?:build|b|check|c|clippy|test|t|run|r|doc|bench|install)"
    r"|dx\s+(?:build|serve|bundle))\b"
)


def main() -> int:
    try:
        command = json.load(sys.stdin).get("tool_input", {}).get("command", "")
    except (json.JSONDecodeError, AttributeError):
        return 0
    if not BUILD.search(command) or not os.path.ismount("/mnt/c"):
        return 0

    host = os.statvfs("/mnt/c")
    c_free = host.f_bavail * host.f_frsize

    # Only trust the slack when exactly one vhdx is found; otherwise count none.
    slack = 0
    vhdx = glob.glob("/mnt/c/Users/*/AppData/Local/wsl/*/ext4.vhdx")
    if len(vhdx) == 1:
        root = os.statvfs("/")
        used = (root.f_blocks - root.f_bfree) * root.f_frsize
        slack = max(0, os.path.getsize(vhdx[0]) - used)

    room = (c_free + slack) / GiB
    if room >= MIN_GB and c_free / GiB >= C_MIN_GB:
        return 0

    print(
        f"disk-guard: blocked. C: free {c_free / GiB:.1f} GiB (floor {C_MIN_GB:.0f}), "
        f"vhdx slack {slack / GiB:.1f}, real room {room:.1f} (floor {MIN_GB:.0f}). "
        "A full C: hangs the whole WSL VM. Low room: delete target/**/incremental and "
        "test/binary link products (never .rlib). Low C: with slack to spare: compact the "
        "vhdx from Windows with WSL shut down. Then retry.",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
