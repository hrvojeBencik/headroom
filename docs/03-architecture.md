# Headroom: Architecture

Status: approved, 2026-11-26

## Stack
| Layer | Choice | Version |
|---|---|---|
| Language | Swift, Swift 6 language mode with strict concurrency | Swift 6.4 |
| IDE and build | Xcode | 27.0 |
| Project generation | XcodeGen, from `project.yml` | 2.x |
| UI | SwiftUI, with AppKit only where SwiftUI has no API | macOS 14 SDK features |
| Menu bar | SwiftUI `MenuBarExtra` with `.window` style | macOS 14 |
| State | Observation framework (`@Observable`) | macOS 14 |
| Core logic | Local Swift package `HeadroomKit` | swift-tools-version 6.0 |
| Disk information | DiskArbitration framework and `URLResourceValues` | system |
| Disk commands | `/usr/sbin/diskutil` | system |
| Copying | `/usr/bin/ditto` | system |
| Login item | ServiceManagement `SMAppService.mainApp` | system |
| Notifications | UserNotifications | system |
| Tests | Swift Testing in `HeadroomKit` | bundled with Swift 6.4 |
| CI and releases | GitHub Actions on `macos-26` runners with Xcode 27 selected | n/a |
| Packaging | `hdiutil` DMG, Homebrew cask in a tap repository | system |
| Third-party dependencies | none | n/a |

## Layers and folder structure
```
headroom/
  project.yml                     XcodeGen definition; the .xcodeproj is generated and not committed
  Makefile                        make project, make test, make dmg
  App/                            macOS app target "Headroom"
    HeadroomApp.swift             App entry: MenuBarExtra, main Window, Settings scene
    AppModel.swift                Global @Observable state shared by all scenes
    MenuBar/                      Menu bar panel views
    Overview/                     Overview screen
    Clean/                        Clean screen, review list, summary sheet
    Drives/                       Drives screen, erase sheet, move folder sheet
    History/                      History screen and detail
    Onboarding/                   Onboarding window
    Settings/                     Settings tabs
    Shared/                       Small reusable views: SizeText, UsageBar, StateBadge
    Resources/                    Assets.xcassets, Localizable.xcstrings, Info.plist
  Packages/HeadroomKit/
    Package.swift
    Sources/HeadroomKit/
      Catalog/                    Rule model, RuleCatalog loader, rules.json resource
      Scan/                       Scanner, size calculation, project artifact finder
      Clean/                      Cleaner: trash, delete, run command; CleanRun recording
      Safety/                     PathGuard, RunningAppCheck
      Drives/                     DriveMonitor (DiskArbitration), DriveFormatRating, DriveEraser
      Relocation/                 Relocator, RelocationVerifier, RelocationHealthChecker, targets
      Shell/                      ProcessRunner: runs a command with arguments, timeout, captured output
      Store/                      JSONStore for settings, relocations and history
    Tests/HeadroomKitTests/       Unit and file-system tests against temporary folders
  scripts/make-dmg.sh             Builds the release DMG
  .github/workflows/              ci.yml for pull requests, release.yml for version tags
  docs/                           Project documentation
```
- The app target holds views and view state only. Every file system or process action lives in `HeadroomKit`.
- `HeadroomKit` imports Foundation, DiskArbitration and AppKit's `NSWorkspace` only.
- The app is not sandboxed. Hardened Runtime is on.
- Release builds are signed with a Developer ID Application certificate, which keeps the Full Disk Access grant across updates.
- Repository secrets hold the certificate as a base64 `.p12`, its password, and the App Store Connect API key.
- The app sets `LSUIElement` to true. It shows a Dock icon only while the main window is open.

## Data storage
| Entity | Location | Format |
|---|---|---|
| Rule | `rules.json` bundled in `HeadroomKit` resources | JSON, read-only |
| Finding | Memory only, inside `AppModel` | not persisted |
| CleanRun | `~/Library/Application Support/Headroom/history.jsonl` | one JSON object per line, appended |
| Relocation | `~/Library/Application Support/Headroom/relocations.json` | JSON array, written atomically |
| Relocation marker | `/<drive>/Headroom/.headroom.json` | JSON with relocation ids and target ids |
| Drive | Read live from DiskArbitration | not persisted |
| Settings | `UserDefaults` under the bundle id | property list |

- The drive marker lets the app recognise its folders after a reinstall.
- Nothing syncs between machines.
- History keeps the newest 500 clean runs and drops older ones.

### Command rules
| Rule id | Cleanup command | Size command |
|---|---|---|
| simulator.unavailable | `xcrun simctl delete unavailable` | `xcrun simctl list devices unavailable -j`, then allocated size of each device folder |
| packages.pnpm | `pnpm store prune` | `pnpm store path`, then allocated size of that folder |
| packages.homebrew | `brew cleanup --prune=all` | `brew --cache`, then allocated size of that folder |
| packages.go | `go clean -modcache` | `go env GOMODCACHE`, then allocated size of that folder |
| docker.prune | `docker system prune -f` | `docker system df --format json`, one object per line, parsing each human-readable "Reclaimable" value to bytes |

- At launch, the app reads the user's `PATH` once by running `/bin/zsh -l -c 'printf %s "$PATH"'` with a 5 second timeout.
- The app appends `/usr/local/go/bin`, `~/.docker/bin`, `~/Library/pnpm`, `/opt/homebrew/bin` and `/usr/local/bin` when missing.
- Every command runs with that `PATH` in its environment, so `#!/usr/bin/env node` tools such as pnpm find `node`.
- Executables are resolved by searching that `PATH`. A tool not found there counts as not installed.
- Each command has a 10 minute timeout. A timeout records the finding as failed.
- The pnpm, Homebrew and Docker size figures are upper bounds, and the review screen labels them "up to".

## External services and APIs
| Service | Used for | Auth | Failure behaviour |
|---|---|---|---|
| DiskArbitration | Drive list, mount and unmount events, eject | none | Drives screen shows an error and a Retry button |
| `diskutil` | Erase as APFS, drive details | none | Erase sheet shows the `diskutil` error text |
| `ditto` | Copying for relocation and restore, into a destination folder created exclusively for the copy | none | Operation stops, partial copy is deleted, source stays untouched |
| Developer tool CLIs | Command rules | none | Finding is marked failed with the command's error output |
| System Settings URL | Opening the Full Disk Access pane | none | Onboarding shows the manual path in text |
| GitHub Actions | CI and release builds | repository secrets | Release is not published |
| Apple notary service | Notarizing each release DMG in the release workflow, through `xcrun notarytool` | App Store Connect API key in repository secrets | Release is not published |

- For APFS drives, DiskArbitration reports the synthesized container disk, not the physical disk.
- The app finds the physical disk from `diskutil info -plist <volume>`: the `APFSPhysicalStores` entry, without its slice suffix.
- For other formats, the physical disk is the volume's whole disk from DiskArbitration.
- Erase and Eject always act on the physical disk, stored as `physicalDiskBsdName`.
- Erase runs `diskutil eraseDisk APFS <name> GPT <physicalDiskBsdName>` as the user.
- Repair does not use `ditto`: it copies each missing or older file and link with `FileManager.copyItem` to a temporary `.<name>.headroom-repair-<UUID>` name beside its target, then renames it into place.

## State management
- `AppModel` is the single global `@Observable` object, created in `HeadroomApp` and passed through the environment.
- `AppModel` holds internal disk status, drives, relocations, the current scan and its findings, the running clean run, and settings.
- Each service in `HeadroomKit` is an `actor` or a `Sendable` struct. `AppModel` calls them with `async` methods.
- `AppModel` runs on the main actor. Services report progress through `AsyncStream`.
- Screen-local state stays in `@State` inside the view: selection, sort order, sheet visibility, text field content.
- A rule of thumb for placement: state that two scenes show is global, everything else is screen-local.

## Navigation
| Route | Screen | Parameters | Guards |
|---|---|---|---|
| Menu bar panel | MenuBarPanel | none | none |
| Window "main", sidebar `overview` | OverviewView | none | onboarding done |
| Window "main", sidebar `clean` | CleanView | scan to run on appear, Bool | onboarding done |
| Window "main", sidebar `drives` | DrivesView | none | onboarding done |
| Window "main", sidebar `history` | HistoryView | selected run id, optional | onboarding done |
| Window "onboarding" | OnboardingView | none | onboarding not done |
| Settings scene | SettingsView | tab | none |

- The main window uses `NavigationSplitView` with a sidebar of the four routes.
- Sheets on the Clean and Drives screens are presented with `.sheet` and `.confirmationDialog`.
- Opening the main window or onboarding uses `openWindow(id:)`.

## Security
- The app runs as the logged-in user and holds no persistent elevated privileges.
- There is no administrator fallback: when macOS refuses an erase, Headroom points to Disk Utility.
- `PathGuard` checks every path immediately before trash, delete, copy, rename or link creation.
- `PathGuard` resolves every path, including its allowed zones, with `realpath(3)`.
- `PathGuard` compares resolved path components, not string prefixes.
- `realpath(3)` keeps `/private` in temporary paths, so tests with a fake home in a temp folder compare correctly.
- `PathGuard` is constructed with the home folder and its drive zones (each mounted drive's `Headroom` folder, the relocation destinations and project roots on drives), so tests inject fakes. A removal passes the rule's location with each check.
- Deletion uses `FileManager.removeItem`, which removes links without following them.
- Trash uses `FileManager.trashItem`.
- Commands run through `Process` with an argument array.
- Exactly two fixed strings go through an interpreter: the login PATH read and the osascript call that asks Finder to empty the Trash.
- Drive names from the user are validated: 1 to 255 characters and at most 255 UTF-8 bytes, no `/`, no `:` and no control characters.
- The rule catalog is part of the signed app bundle. The app loads no rules from disk or network.
- The app requests Full Disk Access through the user, and works with reduced coverage without it.

## Testing strategy
- `HeadroomKit` has unit tests that run with `swift test` on CI.
- File system tests build a fake home folder in a temporary directory and point every service at it.
- `PathGuard` tests cover each protected path, link escapes, `..` components, and paths with trailing slashes.
- Scanner tests cover rule matching, `*` levels, excludes, the 1 MB cutoff, and unreadable folders.
- Project artifact tests cover each manifest pairing, the stale threshold, the depth limit, and link skipping.
- Cleaner tests check that only checked findings are removed and that removed links leave targets intact.
- Relocator tests cover copy, verification failure, backup, link, undo, delete backup, restore and repair.
- Relocation health tests simulate a missing drive with a missing destination folder.
- `rules.json` has a test that validates every rule against the data model and checks ids are unique.
- `ProcessRunner` tests use `/bin/echo` and `/bin/sleep` for output capture and timeouts.
- DiskArbitration, `diskutil` erase and the SwiftUI views have no automated tests. They need real hardware or are thin.
- Those parts follow a manual checklist in `docs/manual-test.md`, run before every release with a spare USB drive.

## Open questions
- None.
