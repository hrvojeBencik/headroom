# Headroom: Functional Spec

Status: approved, 2026-11-26

## Features

### Quick scan
- A quick scan checks every rule in the bundled rule catalog and the configured project roots.
- A quick scan never walks the whole disk. It reads only rule locations and project roots.
- Each match becomes a finding with a path, a size, a last-modified date and a volume.
- Sizes are allocated sizes on disk and are estimates.
- APFS clones and local snapshots share blocks, so a finding's size can exceed what removal frees.
- When a rule location is a relocation link, the scan follows that one link to the drive.
- When a project root is a relocation link, the scan follows that one link. It follows no other links.
- Findings under 1 MB are hidden.
- The scan shows progress per rule group and is cancellable at any time.
- A location the app cannot read becomes a finding with the status "Needs access", size unknown.
- A command-based rule whose tool is not installed is skipped and not shown.
- A command-based rule whose tool is installed but not running shows "Start <tool> to measure".

### Rule catalog
- The catalog is a bundled JSON file reviewed through pull requests. Users cannot edit it in the app.
- Every rule states what it removes, what rebuilds it, and which apps must be quit first.
- The catalog for version 1 is:

| Rule id | Group | Location | Method | Default action | Checked by default | Rebuilt by | Quit first |
|---|---|---|---|---|---|---|---|
| xcode.derived-data | Xcode | `~/Library/Developer/Xcode/DerivedData/*` | files | delete | yes | next Xcode build | Xcode |
| xcode.device-support | Xcode | `~/Library/Developer/Xcode/*DeviceSupport/*` | files | delete | yes | reconnecting a device on that OS version | Xcode |
| xcode.previews | Xcode | `~/Library/Developer/Xcode/UserData/Previews` | files | delete | yes | next SwiftUI preview | Xcode |
| xcode.archives | Xcode | `~/Library/Developer/Xcode/Archives/*` | files | trash | no | not rebuilt; needed to read crash reports | Xcode |
| simulator.caches | Xcode | `~/Library/Developer/CoreSimulator/Caches` | files | delete | yes | next simulator launch | Simulator |
| simulator.unavailable | Xcode | `xcrun simctl delete unavailable` | command | run | yes | not needed; these runtimes are gone | Simulator |
| android.gradle-caches | Android | `~/.gradle/caches` | files | delete | yes | next Gradle build | Android Studio |
| android.gradle-wrapper | Android | `~/.gradle/wrapper/dists/*` | files | delete | yes | next Gradle build downloads it | Android Studio |
| android.avd | Android | `~/.android/avd/*.avd` | files | trash | no | not rebuilt; recreate in Device Manager | Android Studio |
| android.system-images | Android | `~/Library/Android/sdk/system-images/*` | files | trash | no | SDK Manager download | Android Studio |
| packages.npm | Packages | `~/.npm/_cacache` | files | delete | yes | next npm install | none |
| packages.yarn | Packages | `~/Library/Caches/Yarn` | files | delete | yes | next yarn install | none |
| packages.pnpm | Packages | `pnpm store prune` | command | run | yes | next pnpm install | none |
| packages.pub | Packages | `~/.pub-cache/hosted` | files | delete | yes | next flutter pub get | none |
| packages.cocoapods | Packages | `~/Library/Caches/CocoaPods` | files | delete | yes | next pod install | none |
| packages.homebrew | Packages | `brew cleanup --prune=all` | command | run | yes | next brew install | none |
| packages.pip | Packages | `~/Library/Caches/pip` | files | delete | yes | next pip install | none |
| packages.cargo | Packages | `~/.cargo/registry/cache`, `~/.cargo/registry/src` | files | delete | yes | next cargo build | none |
| packages.go | Packages | `go clean -modcache` | command | run | yes | next go build | none |
| docker.prune | Docker | `docker system prune -f` | command | run | no | images are pulled again on demand | none |
| general.app-caches | General | `~/Library/Caches/*`, excluding folders other rules cover | files | delete | no | the owning app | the owning app |
| general.logs | General | `~/Library/Logs/*` | files | delete | yes | not needed | none |
| general.trash | General | `~/.Trash` | files | delete | no | not applicable | none |

- A `*` in a location matches one folder level. Each match is its own finding.
- Command rules measure size with a matching read-only command. The table lives in the architecture document.
- `docker.prune` shows its size as "up to", because Docker's estimate counts images that `prune -f` keeps.
- `docker.prune` states that Docker Desktop returns space to the Mac only when its disk image shrinks.

### Project artifacts
- The scan looks for build artifact folders inside each project root, up to 5 levels deep.
- An artifact folder counts only when its sibling manifest file exists:

| Artifact folder | Required sibling |
|---|---|
| `node_modules` | `package.json` |
| `build` | `pubspec.yaml`, `build.gradle`, or `build.gradle.kts` |
| `.dart_tool` | `pubspec.yaml` |
| `Pods` | `Podfile` |
| `.gradle` | `settings.gradle`, `settings.gradle.kts`, `build.gradle`, or `build.gradle.kts` |
| `target` | `Cargo.toml` |
| `.next` | `next.config.js`, `next.config.mjs`, or `next.config.ts` |

- A project is the folder that holds the manifest.
- A project is stale when no file in it changed for the stale threshold, 30 days by default.
- The activity check reads file and folder modification dates up to 8 levels deep, plus `.git/HEAD`, `.git/index` and `.git/logs/HEAD`.
- The check stops at the first change newer than the threshold. A project with more than 20,000 entries counts as active.
- Artifact folders, `.git`, hidden folders and links are excluded from the activity check.
- Only artifacts of stale projects become findings. Their default action is delete, checked by default.
- The scan never descends into artifact folders, `.git`, or symbolic links.
- Default project roots are those of `~/Projects`, `~/Developer`, `~/Documents/Projects`, `~/code`, `~/dev`, `~/src` and `~/workspace` that exist.

### Review and clean
- The review screen lists findings grouped by rule group, with each group's total size.
- Each finding shows its path, size, last-modified date, volume, and the rule's "Rebuilt by" text.
- The user checks or unchecks each finding and each group.
- For file findings, the user picks Trash or Delete permanently per finding.
- The user sets the action for a whole group in one step.
- Command findings show the exact command and offer only Run.
- The Clean button shows the total size and the count of checked findings.
- Clicking Clean opens a confirmation that lists counts and sizes per action.
- Permanent deletion needs a second confirmation in a sheet where Return and Esc cancel.
- Only findings confirmed in that sheet are deleted permanently, on every path including Retry.
- When a quit-first app is running, its findings are held back. The app names the app and offers Retry.
- Findings are processed one at a time with visible progress. The user can stop after the current finding.
- Each finding ends as removed, failed with a reason, or skipped.
- The summary headline is the measured change in free space on each affected volume.
- Below it, the summary shows the estimated size removed, the size moved to the Trash, and failures.
- History records both the measured change and the estimated size.
- When items went to the Trash, the summary says the space returns only after emptying the Trash.
- The summary offers Empty Trash, behind a destructive confirmation.

### Safety rules
- Every removal passes the path guard immediately before it runs.
- The path guard resolves symbolic links and requires the real path to sit inside the rule's location.
- The path guard always refuses these paths: `/`, the home folder, `~/Library`, `~/Documents`, `~/Desktop`, `~/Downloads`, `~/Pictures`, `~/Movies`, `~/Music`.
- The path guard refuses any `.git` folder.
- Outside the home folder, the path guard allows only these drive zones:

| Zone | Allowed operations |
|---|---|
| `/<drive>/Headroom/` and everything inside it | copy, rename, link, trash, delete |
| The destination folder of each relocation on that drive | copy, rename, link, trash, delete |
| A project root the user added that lies on a connected drive | trash, delete of project artifact findings |

- The path guard refuses the drive's mount path itself and every other path on the drive.
- A finding that resolves into a relocation destination counts as inside its rule location.
- Removal never follows symbolic links. A link inside a removed folder is removed as a link.
- The app never removes anything that is not a finding the user checked.
- The app keeps no elevated privileges for cleaning. Cleaning runs as the logged-in user.

### History
- Every clean run is recorded with its start time, end time, and each finding's path, size, action and result.
- The History screen lists runs newest first and shows each run's details.
- The user deletes history from Settings.

### Drives
- The Drives screen lists every mounted external physical drive.
- Network volumes, disk images and the startup disk are not listed.
- Each drive shows its name, format, capacity, free space, and its relocations.
- The app rates each format:

| Format | Rating | Message |
|---|---|---|
| APFS | Ready | Ready for projects and caches. |
| Mac OS Extended (HFS+) | Usable | Works. APFS is faster on SSDs. |
| exFAT, FAT32, NTFS | Not suitable | Breaks file permissions and links that git, Xcode and Gradle need. |

- For drives rated Not suitable or Usable, the app offers Erase as APFS.
- Erase shows the drive name, capacity, used space and every volume on that physical disk.
- Erase requires the user to type the drive name exactly before the Erase button enables.
- Erase is refused for internal disks, the startup disk, and drives that hold relocations.
- Erase uses the GUID partition scheme and the name the user enters, defaulting to the current name.
- If macOS refuses the erase for lack of rights, the app explains how to erase the drive in Disk Utility.
- After erasing, the app explains that Finder offers encryption through right-click, Encrypt.
- Each drive offers Eject. When the drive is busy, the app says so and names the blocking process when macOS reports it.

### Relocation
- The user moves a folder from the internal disk to a drive rated Ready or Usable.
- The app leaves a symbolic link at the original path, so tools keep using the same path.
- The relocation targets for version 1 are:

| Target id | Source | Destination on drive | Quit first |
|---|---|---|---|
| projects | a folder in the home folder the user picks | `/<drive>/<folder name>` | Xcode, Android Studio, Visual Studio Code |
| xcode.derived-data | `~/Library/Developer/Xcode/DerivedData` | `/<drive>/Headroom/xcode.derived-data` | Xcode |
| xcode.archives | `~/Library/Developer/Xcode/Archives` | `/<drive>/Headroom/xcode.archives` | Xcode |
| xcode.device-support | `~/Library/Developer/Xcode/iOS DeviceSupport` | `/<drive>/Headroom/xcode.device-support` | Xcode |
| simulator.devices | `~/Library/Developer/CoreSimulator/Devices` | `/<drive>/Headroom/simulator.devices` | Simulator, Xcode |
| android.sdk | `~/Library/Android/sdk` | `/<drive>/Headroom/android.sdk` | Android Studio |
| android.avd | `~/.android/avd` | `/<drive>/Headroom/android.avd` | Android Studio |
| gradle | `~/.gradle` | `/<drive>/Headroom/gradle` | Android Studio |
| pub-cache | `~/.pub-cache` | `/<drive>/Headroom/pub-cache` | none |
| npm | `~/.npm` | `/<drive>/Headroom/npm` | none |
| cocoapods | `~/Library/Caches/CocoaPods` | `/<drive>/Headroom/cocoapods` | none |

- `/<drive>` is the drive's mount path, for example `/Volumes/T7`.
- The `projects` source picker refuses the home folder and the folders the path guard protects.
- Before relocating, the app checks these preconditions:
  - The source is a real folder, not a link.
  - The destination does not exist.
  - The drive has free space of at least the source size plus 2 GB.
  - No quit-first app is running.
  - For `gradle`, no Gradle daemon is running. The app offers to stop the daemons.
  - For `simulator.devices`, all simulators are shut down. The app offers to shut them down.
- Relocation copies with metadata, permissions, extended attributes and links preserved.
- After copying, the app verifies that file count, link count and total bytes match the source.
- After verification, the app renames the source to a hidden backup in the same folder.
- The backup name is `.<folder name>.headroom-backup`.
- The app then creates the link and sets the relocation state to Awaiting confirmation.
- In Awaiting confirmation, the user picks Delete backup or Undo.
- Delete backup removes the backup permanently, after confirmation, and sets the state to Active.
- Undo removes the link, renames the backup back, and deletes the drive copy after confirmation.
- Cancelling during the copy deletes the partial copy and leaves the source untouched.
- A failed verification deletes the copy, leaves the source untouched, and reports which counts differ.

### Restore
- The user restores any Active relocation to the internal disk.
- Restore requires the drive to be connected and internal free space of the size plus 2 GB.
- Restore checks the same quit-first apps as relocation.
- Restore copies the drive folder to `<source>.headroom-restore`, verifies it, removes the link, and renames the copy to the source.
- After restoring, the app asks whether to delete the drive copy. Deleting is the default button.

### Relocation health
- The app checks every relocation at launch, on every drive mount and unmount, and every 5 minutes.
- Each relocation has one state:

| State | Meaning |
|---|---|
| Awaiting confirmation | Copied and linked; the internal backup still exists. |
| Active | Linked, drive connected, destination present. |
| Drive missing | The drive is not connected. |
| Destination missing | The drive is connected but the destination folder is gone. |
| Broken | The source is no longer a link to the destination. |

- The app recognises a drive by its volume UUID, never by its name or mount path.
- macOS mounts a drive at `/Volumes/<name> 1` when the name is taken, and moves the path on rename.
- On every mount, the app compares each relocation's link target with the drive's current mount path.
- When they differ, the app rewrites the link to the current path without asking, and notes it on the Drives screen.
- A rewrite happens only when the source is still a link and the destination exists on the mounted drive.
- When a drive with relocations unmounts, the app posts a notification naming the drive and the relocation count.
- While any relocation is Drive missing, Destination missing or Broken, the menu bar icon shows a warning badge.
- For Broken relocations where a real folder replaced the link, the app offers Repair.
- Repair copies the new folder's contents into the destination, verifies, removes the folder, and recreates the link.
- Repair never overwrites a newer file in the destination with an older one.

### Menu bar item
- The menu bar item is always present while the app runs.
- Its panel shows internal disk free space, total size and a usage bar.
- It shows each connected drive with free space, or "Not connected" for drives that hold relocations.
- It shows the reclaimable size from the last scan and the time of that scan.
- It shows pending backups and relocation warnings when present.
- Its commands are Quick Scan, Open Headroom, Eject <drive> per drive, Settings, and Quit.
- Quick Scan from the panel runs the scan and opens the review screen with the results.
- Free space values refresh every 60 seconds and on every mount and unmount.

### Low space alert
- The app posts a notification when internal free space drops below the threshold, 20 GB by default.
- It posts once per crossing and again only after free space rises above the threshold plus 5 GB.

### Onboarding
- First launch opens the onboarding window.
- Step 1 explains what the app does and states that it never removes anything without review.
- Step 2 explains Full Disk Access and opens the matching System Settings pane.
- The app detects the grant within 2 seconds and moves on. The user can skip this step.
- Without Full Disk Access, macOS asks only for Desktop, Documents, Downloads, removable volumes and iCloud Drive.
- Other protected locations fail without a prompt and show "Needs access" in the scan.
- The app detects Full Disk Access by attempting to read `~/Library/Application Support/com.apple.TCC/TCC.db`.
- Step 3 offers Launch at login, off by default.

### Settings
- General: Launch at login, low space threshold in GB (5 to 200).
- Projects: project roots list with add and remove, stale threshold in days (7 to 365).
- History: Delete history.

## User flows

### First clean
1. The user installs Headroom with Homebrew and opens it.
2. Onboarding runs and the user grants Full Disk Access.
3. The user clicks Quick Scan on the Overview screen.
4. The Clean screen fills with findings grouped by rule group.
5. The user reviews findings, unchecks some, and switches some to Trash.
6. The user clicks Clean and confirms.
7. The app quits nothing itself; it asks the user to quit Xcode and the user retries.
8. The summary shows space freed and space in the Trash.

### Prepare a new SSD
1. The user plugs in the SSD.
2. The Drives screen shows it as exFAT, rated Not suitable.
3. The user clicks Erase as APFS, reads the warning and types the drive name.
4. The app erases the drive and shows it as APFS, rated Ready.

### Move projects to the SSD
1. On the Drives screen, the user clicks Move folder and picks the `projects` target.
2. The user picks `~/Projects` as the source.
3. The app checks preconditions and asks the user to quit Visual Studio Code.
4. The app copies, verifies, creates the backup and the link.
5. The user opens a project from `~/Projects` and builds it.
6. The user returns and clicks Delete backup. The relocation becomes Active.

### Move tool caches to the SSD
1. On the Drives screen, the user clicks Move folder and checks several cache targets.
2. The app shows each target's size and the total against free space on the drive.
3. The app relocates the targets one after another.
4. Each target ends in Awaiting confirmation or failed with a reason.

### Work without the SSD
1. The user unplugs the SSD without ejecting.
2. The app posts a notification that relocated folders are unavailable.
3. The menu bar icon shows a warning badge.
4. The user plugs the SSD back in, and the badge clears within 5 seconds.

### Restore a relocation
1. On the Drives screen, the user picks an Active relocation and clicks Move back.
2. The app checks internal free space and quit-first apps.
3. The app copies, verifies and swaps the link for the folder.
4. The user confirms deleting the drive copy.

## Data model

### Rule
| Field | Type | Required | Meaning |
|---|---|---|---|
| id | String | yes | Stable rule id, for example `xcode.derived-data`. |
| group | String | yes | One of xcode, android, packages, docker, projects, general. |
| name | String | yes | Display name. |
| summary | String | yes | One sentence on what the data is. |
| rebuiltBy | String | yes | What recreates the data after removal. |
| method | String | yes | `files` or `command`. |
| locations | [String] | for files | Path patterns starting with `~`; `*` matches one level. |
| excludes | [String] | no | Path patterns left out of the matches. |
| command | [String] | for command | Executable and arguments that perform the cleanup. |
| sizeCommand | [String] | for command | Read-only command that reports reclaimable bytes. |
| defaultAction | String | yes | `trash`, `delete` or `run`. |
| checkedByDefault | Bool | yes | Whether new findings start checked. |
| quitFirst | [String] | no | Bundle ids of apps that must not run during removal. |

### Finding
| Field | Type | Required | Meaning |
|---|---|---|---|
| id | UUID | yes | Identity within one scan. |
| ruleId | String | yes | Rule that produced it; `projects.<artifact>` for project artifacts. |
| path | URL | for files | Folder or file to remove. |
| sizeBytes | Int64 | no | Allocated size; empty when unreadable. |
| lastModified | Date | no | Newest modification date. |
| volume | String | yes | `internal` or a drive volume UUID. |
| action | String | yes | `trash`, `delete` or `run`. |
| isChecked | Bool | yes | Whether the next clean run includes it. |
| status | String | yes | `ready`, `needsAccess`, `toolNotRunning`. |

### CleanRun
| Field | Type | Required | Meaning |
|---|---|---|---|
| id | UUID | yes | Identity. |
| startedAt | Date | yes | Start time. |
| finishedAt | Date | no | End time; empty while running. |
| items | [CleanRunItem] | yes | One per processed finding. |
| freedBytes | Int64 | yes | Estimated bytes removed permanently or by commands. |
| measuredFreedBytes | Int64 | yes | Measured change in free space across affected volumes. |
| trashedBytes | Int64 | yes | Bytes moved to the Trash. |

### CleanRunItem
| Field | Type | Required | Meaning |
|---|---|---|---|
| ruleId | String | yes | Rule of the finding. |
| path | String | yes | Path, or the command line for command rules. |
| sizeBytes | Int64 | no | Size at scan time. |
| action | String | yes | `trash`, `delete` or `run`. |
| result | String | yes | `removed`, `failed` or `skipped`. |
| error | String | no | Reason for a failure or a skip. |

### Drive
| Field | Type | Required | Meaning |
|---|---|---|---|
| volumeUUID | String | yes | APFS or HFS+ volume UUID; stable across mounts. |
| name | String | yes | Volume name. |
| bsdName | String | yes | Volume device, for example `disk4s1`. |
| physicalDiskBsdName | String | yes | Physical disk, for example `disk4`; for APFS, the container's physical store. |
| format | String | yes | `apfs`, `hfs`, `exfat`, `msdos`, `ntfs` or `other`. |
| capacityBytes | Int64 | yes | Volume capacity. |
| freeBytes | Int64 | yes | Free space. |
| mountPath | URL | no | Mount path; empty when not mounted. |

### Relocation
| Field | Type | Required | Meaning |
|---|---|---|---|
| id | UUID | yes | Identity. |
| targetId | String | yes | Target id from the relocation table. |
| sourcePath | String | yes | Original path, which holds the link. |
| destinationPath | String | yes | Folder path relative to the drive mount path. |
| driveVolumeUUID | String | yes | Drive that holds the destination. |
| driveName | String | yes | Drive name at relocation time, for messages. |
| state | String | yes | `awaitingConfirmation`, `active`, `driveMissing`, `destinationMissing`, `broken`. |
| sizeBytes | Int64 | yes | Size at relocation time. |
| backupPath | String | no | Internal backup path while Awaiting confirmation. |
| createdAt | Date | yes | Relocation time. |

### Settings
| Field | Type | Required | Meaning |
|---|---|---|---|
| projectRoots | [String] | yes | Folders searched for project artifacts. |
| staleDays | Int | yes | Stale threshold, default 30. |
| lowSpaceThresholdGB | Int | yes | Low space alert threshold, default 20. |
| launchAtLogin | Bool | yes | Default false. |
| onboardingDone | Bool | yes | Default false. |
| lastScanAt | Date | no | Time of the last completed scan. |
| lastScanReclaimableBytes | Int64 | no | Total checked size of the last scan. |

## Screens
| Screen | Purpose | Entry from | Leads to |
|---|---|---|---|
| Menu bar panel | Disk status and basic commands | Menu bar icon | Overview, Clean, Settings |
| Onboarding | Explain the app and request Full Disk Access | First launch | Overview |
| Overview | Internal disk usage, last scan, drives, warnings | Sidebar, menu bar panel | Clean, Drives |
| Clean | Scan, review findings, run a clean | Sidebar, Quick Scan | Clean summary sheet |
| Clean summary sheet | Result of a clean run | Clean | Clean, History |
| Drives | External drives, format, erase, relocations | Sidebar | Erase sheet, Move folder sheet |
| Erase sheet | Confirm and run an APFS erase | Drives | Drives |
| Move folder sheet | Pick targets, check preconditions, run relocation | Drives | Drives |
| History | Past clean runs | Sidebar, Clean summary sheet | History detail |
| Settings | General, Projects, History tabs | Menu bar panel, app menu | none |

## Non-functional requirements
- Runs on macOS 14 Sonoma and later, as a universal binary for Apple silicon and Intel.
- A quick scan finishes in under 30 seconds on an Apple silicon Mac with 500 GB used.
- No main-thread block lasts longer than 100 ms. Scanning, copying and removal run off the main thread.
- While idle, the app uses under 1% CPU and under 80 MB of memory.
- The app makes zero network requests and collects no telemetry.
- Every control has a VoiceOver label, and every screen is usable with the keyboard alone.
- The interface uses system colors and fonts, so Dark Mode, Increase Contrast and Reduce Motion work.
- All user-facing strings live in a String Catalog, with English as the base language.
- Version 1 ships in English only.

## Type-specific
- The app is free and open source under the MIT license.
- Source lives in a public GitHub repository.
- Each release publishes a DMG on GitHub Releases, built by a GitHub Actions workflow on a version tag.
- The repository is `github.com/hrvojeBencik/headroom`. The bundle id is `io.github.hrvojebencik.headroom`.
- A Homebrew tap repository `hrvojeBencik/homebrew-tap` provides `brew install --cask hrvojeBencik/tap/headroom`.
- Every release is signed with a Developer ID Application certificate and notarized by Apple, with the ticket stapled to the DMG.
- Pull requests run build and tests on GitHub Actions macOS runners.
- The README states every location the app touches and links to the rule catalog file.

## Open questions
- None.
