# 012: Early-exit project activity check to depth 8

Status: approved, 2026-11-28

## Context
Review of the stale-project finder showed that a 3-level activity window marks active Flutter, monorepo and Android projects as stale.

## Options considered
1. Files up to 3 levels deep. Fast; misjudges active deep projects.
2. Walk up to 8 levels, files and folders, stop at the first fresh entry, cap at 20,000 entries. Slightly slower on stale projects; never treats active work as stale.

## Choice
Option 2.

## Reason
Deleting the artifacts of a project in active use costs the user a full rebuild.
Folder dates catch editors that save by atomic rename.

## Consequences
Scans of large stale projects take longer, bounded by the entry cap.
A project that hits the cap is never cleaned automatically.
