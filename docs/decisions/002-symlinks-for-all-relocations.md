# 002: Symbolic links for every relocation

Status: approved, 2026-11-26

## Context
Projects and tool caches move to an external drive, and every tool must keep working on the old paths.

## Options considered
1. A symbolic link at the original path for every target. One mechanism; works for apps started from the Dock.
2. Environment variables in `~/.zshrc` for Gradle and pub, and Xcode's setting for DerivedData. Official per tool; apps started from the Dock do not read `~/.zshrc`.
3. Tool settings only. Not every target has a setting.

## Choice
Option 1.

## Reason
Android Studio started from the Dock ignores `~/.zshrc`, so option 2 silently writes Gradle data back to the internal disk.
One mechanism means one health check, one restore path and one repair path.

## Consequences
A dangling link makes tools fail loudly while the drive is missing, which the health check reports.
Links break when the mount path changes, so the app rewrites them on mount (decision 009).
