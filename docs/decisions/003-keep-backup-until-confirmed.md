# 003: Keep an internal backup until the user confirms

Status: approved, 2026-11-26

## Context
A relocation moves folders such as `~/Projects` that hold work with no other copy.

## Options considered
1. Delete the source right after verification. Frees space at once; no way back if the copy misbehaves.
2. Move the source to the Trash. The space returns only after emptying the Trash, and the Trash mixes with other items.
3. Rename the source to a hidden backup and delete it only after the user confirms. Safe; space returns one step later.

## Choice
Option 3.

## Reason
Verification checks counts and bytes, not whether every tool works with the new location.
The user confirms after building a project, and only then is the original removed.

## Consequences
The internal disk needs no extra space during relocation, because a rename uses none.
The menu bar panel reminds the user of pending backups.
