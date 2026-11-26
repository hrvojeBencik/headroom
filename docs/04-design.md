# Headroom: Design

Status: approved, 2026-11-26

## Design system
Headroom follows the Apple Human Interface Guidelines for macOS and uses native components only.

- Colours: system semantic colours only, so Dark Mode and Increase Contrast work without extra work.

| Role | Colour |
|---|---|
| Accent | `Color.accentColor`, the user's system accent |
| Primary text | `.primary` |
| Secondary text | `.secondary` |
| Usage bar, used space | `.accentColor` |
| Usage bar, reclaimable space | `.orange` |
| Usage bar, free space | `.quaternary` fill |
| Ready rating and Active state | `.green` |
| Usable rating and Awaiting confirmation state | `.yellow` |
| Not suitable rating and warning states | `.red` |
| Destructive buttons | `role: .destructive` |

- Typography: SF Pro through SwiftUI text styles only. Sizes are never hard-coded.

| Use | Text style |
|---|---|
| Screen title | `.largeTitle` in the toolbar title |
| Section header | `.headline` |
| Body and list rows | `.body` |
| Paths, sizes and dates | `.callout`, sizes with `.monospacedDigit()` |
| Rebuilt-by notes and captions | `.caption`, `.secondary` |

- Sizes use `ByteCountFormatStyle` with the `.file` count style, matching Finder.
- Spacing: SwiftUI default spacing and padding. Custom values come from the scale 4, 8, 12, 16, 20 pt.
- Corner radii: system defaults of `GroupBox`, `Form` and `.borderedProminent` buttons. Custom cards use 10 pt.
- Elevation: none. Depth comes from system materials: the menu bar panel uses the default `MenuBarExtra` window material.

## Screen list
| Screen | States | Notes |
|---|---|---|
| Menu bar panel | normal, scanning, warning, drive not connected | 320 pt wide. Usage bar, drives, last scan, command buttons. |
| Onboarding | step 1, step 2 waiting, step 2 granted, step 3 | 560 by 420 pt window, not resizable. |
| Overview | no scan yet, scan done, warnings | Usage bar with reclaimable segment, group totals, drive cards. |
| Clean | idle, scanning, results, nothing found, cleaning | Toolbar holds Scan and Clean. Results use `List` with `DisclosureGroup` per rule group. |
| Clean summary sheet | success, partial failure | Freed and trashed totals, failure list, Empty Trash. |
| Drives | no drives, drives listed, erasing, relocating | One `GroupBox` per drive with rating, usage bar and relocations. |
| Erase sheet | confirm, typing name, erasing, done, failed | Erase button disabled until the typed name matches. |
| Move folder sheet | pick targets, preconditions failed, copying, verifying, done | Checklist of targets with sizes; progress per target. |
| History | empty, list | `Table` with date, freed, trashed, item count. Detail lists items. |
| Settings | General, Projects, History tabs | `Form` with `.formStyle(.grouped)` in a `TabView`. |

Main window layout sketch:

```
+-----------+------------------------------------------------------+
| Overview  |  Clean                          [Scan] [Clean 42 GB] |
| Clean     |  v Xcode                                    38.2 GB  |
| Drives    |    [x] DerivedData/Runner-abc   21.4 GB  Delete   v  |
| History   |        Rebuilt by the next Xcode build              |
|           |    [x] iOS DeviceSupport/17.4    3.1 GB  Delete   v  |
|           |  > Android                                   9.8 GB  |
|           |  > Packages                                  6.0 GB  |
|           |  > Projects (stale)                         12.5 GB  |
+-----------+------------------------------------------------------+
```

Menu bar panel sketch:

```
+--------------------------------------+
| Macintosh HD          41 GB free     |
| [##########################------]   |
| T7 SSD                612 GB free    |
| Last scan: 42 GB reclaimable, 2h ago |
|--------------------------------------|
| Quick Scan                           |
| Open Headroom                        |
| Eject T7 SSD                         |
|--------------------------------------|
| Settings...                 Quit     |
+--------------------------------------+
```

## Component inventory
| Component | Variants | Used on |
|---|---|---|
| UsageBar | internal disk with reclaimable segment, drive | Menu bar panel, Overview, Drives |
| SizeText | normal, "up to", unknown | every screen with sizes |
| FindingRow | file finding, command finding, needs access, tool not running | Clean |
| ActionPicker | Trash or Delete permanently, as a `Picker` with `.menu` style | Clean |
| GroupHeader | checked, mixed, unchecked, with total size | Clean |
| RatingBadge | Ready, Usable, Not suitable | Drives |
| StateBadge | each relocation state | Drives, Overview, Menu bar panel |
| DriveCard | connected, missing | Overview, Drives |
| TargetChecklistRow | available, already relocated, precondition failed | Move folder sheet |
| ProgressRow | waiting, running with `ProgressView`, done, failed | Clean, Move folder sheet |

All components are compositions of system views: `List`, `Table`, `Toggle`, `Picker`, `GroupBox`, `Form`, `ProgressView`, `Label` and `Gauge`.

## Interaction rules
- Loading: scanning, cleaning, copying and erasing show a determinate `ProgressView` when the total is known, and an indeterminate one otherwise.
- Long operations show the current item's name and a Stop button.
- Empty: Clean with no findings shows `ContentUnavailableView` with the text "Nothing to clean".
- Empty: Drives with no drives shows `ContentUnavailableView` with the text "Connect an external drive".
- Empty: History with no runs shows `ContentUnavailableView` with the text "No clean runs yet".
- Error: failures show inline in the row that failed, with the reason in `.secondary` text and a Retry button.
- Error: an operation that cannot start shows an `.alert` naming the failed precondition and the fix.
- Success: the Clean summary sheet and the relocation done state show the freed or moved size in `.title` style.
- Destructive actions use `.confirmationDialog` with a `role: .destructive` button. Cancel is the default button.
- Permanent deletion and Erase need two confirmations. Erase also needs the typed drive name.
- Keyboard: Command-R scans, Command-Return starts Clean, Space toggles the selected finding, Command-1 to Command-4 switch sidebar items.
- Animation: system default animations only. With Reduce Motion on, progress and list changes do not animate.
- Menu bar icon: SF Symbol `internaldrive`, with `exclamationmark.triangle.fill` as a badge in warning states.
- Notifications use UserNotifications with the app icon. Clicking one opens the matching screen.

## Assets
- Interface icons: SF Symbols, the system set, under Apple's SF Symbols licence for in-app interface use.
- App icon: a custom drawing of a drive with an open space gauge, in the macOS icon grid, made for this project.
- The app icon does not use SF Symbols, because their licence forbids use in app icons.
- Fonts: SF Pro, the system font. No bundled fonts.
- Illustrations: none. Empty states use SF Symbols in `ContentUnavailableView`.

## Open questions
- None.
