# 016: Remove apps to the Trash, with data matched by exact name

Status: proposed, 2026-12-16

## Context
Users want to see which apps take the most space and remove them, together with the data they leave in `~/Library`. Apps live outside the home folder, where `PathGuard` allows no removal, and matching leftover data by a loose name pattern risks removing another app's data.

## Options considered
1. Permanent deletion with fuzzy matching of leftovers (as many uninstallers do). Frees space at once; a wrong match cannot be undone.
2. Move to the Trash through Finder, with data matched only by exact bundle id or exact app name in a fixed set of `~/Library` folders, each item shown and checkable before the move. Space returns only after emptying the Trash; every removal can be put back.

## Choice
Option 2.

## Reason
It keeps decision 011 (review before every removal) and lets Finder handle apps owned by another user with its own password prompt.

## Consequences
`AppUninstaller` has its own checks: the bundle must sit in an Applications folder or one folder below, must not be SIP-protected, Headroom or running, and each data item must be one the inventory found, directly inside its `~/Library` folder, and must pass `PathGuard`. Some leftovers with other names (group containers, launch agents) are not offered.
