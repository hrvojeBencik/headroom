# 014: Path guard location rule and scanner link rules

Status: approved, 2026-11-28

## Context
Review found that a link inside a rule location could lead a removal onto a drive, and that the scanner followed links without limits.

## Options considered
1. Check locations only inside the home folder. Simple; links onto a drive escape the location.
2. Require every path to sit inside its resolved location everywhere, and let the scanner follow only links that point outside home. Strict; relocated caches still work.

## Choice
Option 2.

## Reason
A removal must never leave the folder the user reviewed.
Relocation links always point to an external drive, so following only those keeps relocated caches cleanable.

## Consequences
Each finding carries the folder it was found in, and the cleaner passes that folder to the guard.
A location may not be the home folder or a protected folder.
