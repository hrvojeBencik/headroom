# Headroom: Idea

Status: approved, 2026-11-26

## Problem
Developers on MacBooks run out of internal disk space every few weeks.
Most of that space goes to developer tool data that rebuilds itself.
Examples are Xcode DerivedData, simulators, Gradle and package manager caches, and `node_modules` in old projects.
General-purpose Mac cleaners do not know these locations, or they delete them without explaining what happens next.
Developers who buy an external SSD often leave it in the wrong format.
They also do not know how to move projects and caches onto it without breaking their tools.

## Target user
A developer on a MacBook whose internal disk is almost full.
They build for iOS, Android, Flutter, web or backend, and they own an external SSD that stays plugged in and travels with the laptop.
They install tools from GitHub and Homebrew and read release notes before trusting a tool with their files.

## Value
- The user sees, in one scan, how much space each developer tool uses and what rebuilds it.
- The user frees that space after reviewing every file and folder before anything is removed.
- The user chooses, per item, between moving it to the Trash and deleting it permanently.
- The user moves projects and tool caches to an external SSD, and every tool keeps working on the old paths.
- The user sees internal disk and SSD status from the menu bar at any time.

## Scope in
- Quick scan of a bundled catalog of developer tool locations.
- Review screen listing every finding, with Trash or permanent delete per item.
- Detection of build artifacts in projects that were not modified for a set number of days.
- Use of each tool's own cleanup command where one exists.
- History of every clean run.
- Detection of connected external drives, with their format, capacity and free space.
- Erasing an external drive as APFS after explicit confirmation.
- Relocation of the projects folder and of tool caches to an external drive, with a link at the old path.
- Restoring any relocation back to the internal disk.
- Warnings when a drive that holds relocations is disconnected.
- Menu bar item with disk status and basic commands.
- Distribution as an open source app on GitHub Releases and through a Homebrew tap.

## Scope out
- Freeing RAM: it does not solve a full disk, and macOS manages memory itself.
- Uninstalling apps: other tools do this well, and it widens the risk surface.
- Automatic background cleaning: every removal needs a decision by the user.
- Malware scanning: unrelated to disk space.
- Windows and Linux: the app depends on macOS frameworks.
- A command-line interface: deferred until the app is in use; the core package keeps it cheap to add.
- Copying existing data off an external drive before erasing it: the user handles their own backups.
- Relocating Docker Desktop data: Docker sets its disk image location in its own settings.
- Automatic updates: Homebrew upgrades the app, and GitHub Releases lists new versions.
- Mac App Store distribution: the sandbox blocks access to the locations the app cleans.

## Success criteria
- On the owner's MacBook, the first clean run raises measured free space by at least 20 GB.
- In the test suite, zero files outside catalog locations are removed.
- A quick scan finishes in under 30 seconds on an Apple silicon Mac with 500 GB used.
- After relocating `~/Projects` to the SSD, every project builds without path changes.
- The menu bar item uses under 1% CPU and under 80 MB of memory while idle.

## Open questions
- None.
