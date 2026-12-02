# Plan: Headroom

Generated from tasks.yaml on 2026-12-02. Do not edit; edit tasks.yaml.

Overall: 30/38 tasks done (79%).

## M1: Scan developer data in HeadroomKit with tested safety rules (done)
Progress: 9/9 tasks (100%). Target: 2026-12-04. Done: 2026-11-28.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T001 | Scaffold the app, the package and the test harness | done | 2 |  | 2026-11-26 |
| T002 | Add the process runner with login PATH | done | 2 |  | 2026-11-26 |
| T003 | Build the path guard | done | 3 |  | 2026-11-26 |
| T004 | Write the rule model and the 23-rule catalog | done | 3 |  | 2026-11-26 |
| T005 | Build the size calculator | done | 2 |  | 2026-11-26 |
| T006 | Build the file rule scanner | done | 3 |  | 2026-11-26 |
| T007 | Build the stale project artifact finder | done | 3 |  | 2026-11-26 |
| T008 | Build the command rule sizer | done | 3 |  | 2026-11-26 |
| T009 | Build the scan service | done | 2 |  | 2026-11-26 |

## M2: Clean reviewed findings safely and record history (done)
Progress: 2/2 tasks (100%). Target: 2026-12-08. Done: 2026-11-28.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T010 | Build the cleaner with running-app checks and measured space | done | 4 |  | 2026-11-26 |
| T011 | Add the history and settings stores | done | 2 |  | 2026-11-26 |

## M3: Clean this Mac from the app window and the menu bar (done)
Progress: 5/5 tasks (100%). Target: 2026-12-14. Done: 2026-11-28.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T012 | Build the app model and main window shell | done | 3 |  | 2026-11-26 |
| T013 | Build the clean screen review list | done | 4 |  | 2026-11-26 |
| T014 | Add the clean run, confirmations and summary | done | 3 |  | 2026-11-26 |
| T015 | Build the history screen | done | 1 |  | 2026-11-26 |
| T016 | Build the menu bar panel and overview | done | 2 |  | 2026-11-26 |

## M4: Show, erase and eject external drives (done)
Progress: 3/3 tasks (100%). Target: 2026-12-16. Done: 2026-11-29.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T017 | Build the drive model, monitor and diskutil parsing | done | 3 |  | 2026-11-26 |
| T018 | Build the drive eraser and eject | done | 2 |  | 2026-11-26 |
| T019 | Build the drives screen, erase sheet and drive cards | done | 3 |  | 2026-11-26 |

## M5: Move projects and tool caches to the SSD and back (done)
Progress: 4/4 tasks (100%). Target: 2026-12-22. Done: 2026-12-01.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T020 | Add relocation targets, model, store and journal | done | 2 |  | 2026-11-26 |
| T021 | Build the relocator for relocate, undo and restore | done | 5 |  | 2026-11-26 |
| T022 | Add relocation health, link rewrite, repair and crash recovery | done | 4 |  | 2026-11-26 |
| T023 | Build the move folder sheet and relocation UI | done | 5 |  | 2026-11-26 |

## M6: Warn about low space and missing drives, and onboard new users (done)
Progress: 2/2 tasks (100%). Target: 2026-12-24. Done: 2026-12-01.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T024 | Add notifications, the low space policy and the warning badge | done | 2 |  | 2026-11-26 |
| T025 | Build onboarding and settings | done | 3 |  | 2026-11-26 |

## M7: Ship signed, notarized releases on GitHub and Homebrew (done)
Progress: 2/2 tasks (100%). Target: 2026-12-28. Done: 2026-12-01.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T026 | Add CI, README, license and the manual test checklist | done | 2 |  | 2026-11-26 |
| T027 | Build the signed release pipeline and cask template | done | 3 |  | 2026-11-26 |

## M8: Harden v1.1 from the final review follow-ups (planned)
Progress: 3/11 tasks (27%). Target: 2026-12-08.

| Id | Task | Status | Est. h | Due | Done |
|---|---|---|---|---|---|
| T028 | Make Stop and Quit honour its 90 second limit | todo | 2 |  |  |
| T029 | Re-run crash recovery when a drive mounts while the journal holds an entry | todo | 2 |  |  |
| T030 | Re-check drive identity before deleting a drive copy, undo copy removal and recovery discard | todo | 2 |  |  |
| T031 | Move volume capacity reads and drive realpath calls off the main actor | todo | 2 |  |  |
| T032 | Offer Undo finish when an undo was interrupted after the rename back | todo | 2 |  |  |
| T033 | Design and add the app icon | done | 3 |  | 2026-12-02 |
| T034 | Add decodeIfPresent to AppSettings before adding new fields | todo | 1 |  |  |
| T035 | Harden CI with concurrency, permissions and no auto update | todo | 1 |  |  |
| T036 | Notarize and staple the app inside the DMG and log notarization failures | todo | 2 |  |  |
| T037 | Move CI and release to the xcode-27 runner image | done | 1 |  | 2026-12-02 |
| T038 | Detect Full Disk Access via the system TCC database on macOS 27 | done | 2 |  | 2026-12-02 |
