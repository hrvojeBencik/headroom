# 009: Identify drives by volume UUID and rewrite links on mount

Status: approved, 2026-11-26

## Context
Relocation links point to absolute paths under `/Volumes`, and macOS changes that path on renames and name clashes.

## Options considered
1. Identify the drive by volume UUID and rewrite links to the current mount path on every mount. No admin rights; the app must run to fix links.
2. A fixed mount point through an `fstab` UUID entry. Stable paths; needs admin rights and edits a system file.
3. Identify the drive by name. Simple; breaks on rename and clashes.

## Choice
Option 1.

## Reason
It needs no system file edits and no elevated privileges.
The app already watches mounts for the health check.

## Consequences
If the app is not running when the mount path changes, links stay broken until it starts.
Launch at login reduces that gap.
