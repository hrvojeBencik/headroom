# 007: Not sandboxed, with Full Disk Access requested

Status: approved, 2026-11-26

## Context
The app reads and removes data in other apps' folders and on external drives.

## Options considered
1. App Store sandbox. Safer by default; cannot reach the cleaned locations.
2. No sandbox, Hardened Runtime on, Full Disk Access requested in onboarding. Full coverage; the user grants trust once.

## Choice
Option 2.

## Reason
The sandbox blocks the core feature.
The path guard and review step give the safety the sandbox would have given.

## Consequences
The app works with reduced coverage when the user skips Full Disk Access.
Safety depends on the path guard, which carries the most tests.
