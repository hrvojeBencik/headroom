# 015: Erase and scan protect Headroom's own relocation state

Status: approved, 2026-12-01

## Context
The final review found that erase counted only relocations on mounted volumes, and that the scanner offered Headroom's own backup folders as caches.

## Options considered
1. Count relocations on mounted volumes and let the scanner match every name. Simple; can wipe the only copy or a pending backup.
2. Count relocations by every volume UUID on the physical disk, refuse when the list cannot be read, and never offer Headroom's backup, tombstone, restore or repair names. Slightly more work; protects relocated data.

## Choice
Option 2.

## Reason
An erase wipes every volume on the disk, mounted or not.
A pending backup is the user's safety net until they confirm a move.

## Consequences
Erase needs a readable `diskutil list`.
New Headroom working-file names must be added to the shared artifact check.
