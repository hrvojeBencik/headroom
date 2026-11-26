# 005: Signed and notarized releases on GitHub and a Homebrew tap

Status: approved, 2026-11-26

## Context
The owner wants the app open source on GitHub and installed from there.

## Options considered
1. Unsigned DMG on GitHub Releases. Free; macOS 15 and later block it, and Full Disk Access resets on every update.
2. Developer ID signed and notarized DMG on GitHub Releases, plus the tap `hrvojeBencik/homebrew-tap`. 99 USD a year; opens normally and keeps permissions.
3. The official Homebrew cask repository. Needs notability the project does not have yet.
4. Mac App Store. The sandbox blocks access to the cleaned locations.

## Choice
Option 2, decided by the owner.

## Reason
Without a stable signature, macOS drops the Full Disk Access grant after every update.
Notarization lets users open the app without going through System Settings.

## Consequences
The release workflow needs the certificate and an App Store Connect API key as secrets.
Submission to the official cask repository is revisited once the project has users.
