# Manual test checklist

Run this before each release. Interactive checks need clicks or hardware, so they are not covered by `make test`.

## Before you start

- Use a spare USB stick for every drive check. Never use your main SSD.
- Back up the stick first: erase checks wipe it.
- Use throwaway folders such as `~/HeadroomTest`, never your real `~/Projects`.
- Build the app with `make build`, then launch the built Headroom.app.

## Release checklist

Work through the sections in this order:

1. Task 12: window shell and menu bar icon.
2. Task 13: scan and review list on the Clean screen.
3. Task 14: clean runs, confirmations and the summary.
4. Task 15: History.
5. Task 16: menu bar panel and Overview.
6. Task 19: Drives, erase and eject (spare USB stick).
7. Task 21: relocation, including unplugging during a copy.
8. Task 23: relocation screens, backups, repair and move back.
9. Task 24: notifications and the warning badge.
10. Task 25: onboarding and Settings.

## Task 12: AppModel and main window shell

- [ ] The menu bar icon appears and no Dock icon shows at launch.
- [ ] Menu bar "Open Headroom" opens the window; it shows Overview, Clean, Drives and History in the sidebar, and the Dock icon appears.
- [ ] Command-2 selects Clean; Command-1, 3 and 4 select Overview, Drives and History.
- [ ] Closing the window removes the Dock icon again; the menu bar icon stays.

## Task 13: Clean screen with review list

- [ ] Command-R on the Clean screen starts a scan; progress rows show a spinner then a checkmark per group, and Stop cancels.
- [ ] The scan completes in under 30 s; the Xcode group lists DerivedData folders with sizes.
- [ ] Group checkbox toggles every row in the group; unchecking one row shows the mixed state on the header.
- [ ] Switching a group to "Delete permanently" changes every file row's picker; with mixed actions the group picker shows "Mixed".
- [ ] The "Clean <size>" total matches the sum of the checked rows and is disabled when nothing is checked.
- [ ] Select rows and press Space: all selected rows toggle together.
- [ ] A "Needs access" row shows "Open Settings…", which opens Full Disk Access; a Docker row without Docker running shows "Start Docker to measure"; both rows have disabled, unchecked boxes.
- [ ] Paths show "~" for the home folder; command rows show the command in monospaced text and "Run".
- [ ] A scan with no findings shows "Nothing to clean".

## Task 14

- [ ] Create `~/Library/Developer/Xcode/DerivedData/HeadroomTest` with a 5 MB file. Scan, keep only it checked, set it to Trash, press Clean: the dialog lists "Move to Trash: 1 item (5 MB)" and Cancel is the default.
- [ ] After confirming, the file is in the Trash; the summary shows "Freed on disk", "Moved to Trash", the Trash line and "Empty Trash…" (confirmation says everything in the Trash is deleted). Do not empty the Trash with other content in it.
- [ ] Repeat with Delete permanently: the first dialog shows "Continue", then "Delete permanently?" with a destructive button and Cancel as default.
- [ ] While running, rows show waiting, spinner, checkmark or failure reason; the toolbar shows Stop (Command-.).
- [ ] With Xcode open, clean an Xcode finding: the banner "Quit Xcode to clean N items" appears, nothing is removed; after quitting Xcode, Retry cleans them.
- [ ] "View in History" opens History with the new run; Done dismisses the summary.
- [ ] Press Return in each destructive confirmation (first dialog, Delete permanently, Empty Trash); it must cancel. Esc cancels too.
- [ ] After a run, rows that failed show their reason as a line under the row; held and stopped rows show no state.
- [ ] Tab to the destructive button in DestructiveConfirmSheet; pressing Return still cancels.
- [ ] After a held run, switch a held row to Delete permanently and press Retry: it is not deleted and the banner says items set to Delete permanently need confirmation.

## Task 15

- [ ] With no runs (empty history file), History shows "No clean runs yet".
- [ ] After a clean run, History lists it newest first with Date, Freed on disk, Moved to Trash and Items matching the summary.
- [ ] "View in History" from the summary opens History with that run selected and its items listed below.
- [ ] Selecting another run shows its items: path with "~", size, Trash/Delete/Run, Removed/Failed/Skipped; failed rows show the error in grey.

## Task 16

- [ ] The menu bar panel is 320 pt wide and shows the startup volume name, free space and a usage bar; free space matches Finder's Get Info within 1 GB.
- [ ] With no scan yet the panel says "Not scanned yet"; after a scan it says "Last scan: <size> reclaimable, <relative time>".
- [ ] Quick Scan in the panel opens the main window on Clean and starts a scan; the panel closes (if it stays open, note it).
- [ ] Open Headroom opens the main window; Settings… opens Settings; Quit quits the app.
- [ ] Overview shows the disk box with free of total and the usage bar with an orange reclaimable segment after a scan.
- [ ] With no scan, Overview shows a Quick Scan button that switches to Clean and scans; after a scan it shows "Last scan" with per-group totals.
- [ ] Main window closed: Settings… in the panel opens Settings in front.
- [ ] Main window behind other apps: Open Headroom in the panel brings it to the front.
- [ ] Close Settings and the main window: the Dock icon disappears.
- [ ] While a clean is running, Quick Scan is disabled in the panel and in Overview.

## Task 19

Use a spare USB stick only, never your own SSD.

- [ ] Format the stick as exFAT in Disk Utility. Drives shows it as ExFAT, rated Not suitable, with the message "Breaks file permissions and links that git, Xcode and Gradle need."
- [ ] The stick also appears as a drive card in Overview and as a row in the menu bar panel, with its name and free space.
- [ ] Erase as APFS… opens the sheet with the drive name, capacity, used space and every volume on the disk; the Erase button stays disabled until you type the drive name exactly (case-sensitive).
- [ ] Erase an exFAT stick end-to-end (verifies diskutil info by volume UUID on real hardware). Afterwards Drives shows it as APFS, rated Ready, and the sheet shows "To encrypt this drive, right-click it in Finder and choose Encrypt."
- [ ] Press Return in the erase sheet: it cancels. Esc cancels too.
- [ ] Open an app that has a file open on the stick, then Eject: the alert reads "<drive> is in use by <app>. Quit it and try again."
- [ ] With the main window closed, Eject from the menu bar works.
- [ ] Unplug the stick: it leaves Drives, Overview and the panel within a few seconds. With no drives Drives shows "Connect an external drive".

## Task 21

Run once the relocation screens exist. Use a spare APFS USB stick and a throwaway folder such as `~/HeadroomTest` with a few files, a subfolder named `My App č` and a link; never your real `~/Projects`.

- [ ] Relocate `~/HeadroomTest`, then unplug the stick during the copy: the move fails, `~/HeadroomTest` is still a real folder with every file, there is no `~/.HeadroomTest.headroom-backup`, and after replugging there is no `HeadroomTest` folder on the stick.
- [ ] Relocate again with the stick plugged in: `~/HeadroomTest` becomes a link, Finder opens it on the stick, and `~/.HeadroomTest.headroom-backup` exists. Undo brings the real folder back and removes the stick copy.

## Task 23

Use the spare APFS USB stick from Task 19 and throwaway folders only; never your real `~/Projects` or your own SSD.

- [ ] Create `~/HeadroomTestProjects` with a Flutter sample inside (`flutter create sample`). Drives → the stick → Move folder…: the sheet lists every target with its size or "Not found" (disabled), and the footer shows the total against the stick's free space.
- [ ] Projects row → Choose…: picking the home folder or `~/Documents` shows an alert and is refused; picking `~/HeadroomTestProjects` shows its size and checks the row.
- [ ] Move with Visual Studio Code open: the row lists "Quit Visual Studio Code first." and the "Quit Visual Studio Code" button shows an alert asking you to quit it yourself; nothing is moved. Quit it and click Move again.
- [ ] The move shows Copying, Verifying, Linking, then done with the moved size in large type; the relocation row shows Awaiting confirmation with "Undo" and "Delete backup".
- [ ] `cd ~/HeadroomTestProjects/sample && flutter build macos` succeeds through the old path.
- [ ] Delete backup: the confirmation names the backup size, Return and Esc cancel; confirm it. The state becomes Active and `~/.HeadroomTestProjects.headroom-backup` is gone.
- [ ] The menu bar panel and Overview show "1 backup waiting for confirmation" while a move awaits confirmation, and nothing once it is Active.
- [ ] Unplug the stick: within 5 s the state becomes Drive missing, the menu bar panel and Overview show a warning row, and Drives shows the stick as "Not connected" with the explanation and no actions.
- [ ] Plug it back in, then rename the stick in Finder while it is plugged in: the link is rewritten (`readlink ~/HeadroomTestProjects` shows the new name), the row notes the new location and the state is Active.
- [ ] Move back: progress shows, then the alert "Delete the copy on <drive>?" with Delete as the default button; Delete removes the copy on the stick and `~/HeadroomTestProjects` is a real folder again.
- [ ] Delete backup with a locked file inside: Headroom reports the leftover; Undo is no longer offered.
- [ ] Undo after editing a file through ~/Projects: refused with the 'copy has changed' message. (Use the test folder: move it, edit a file through `~/HeadroomTestProjects`, then Undo.)
- [ ] Quit Headroom mid-copy, relaunch: the source is intact and the partial copy is gone.
- [ ] Move the folder again, replace the link with a real folder (`rm ~/HeadroomTestProjects && mkdir ~/HeadroomTestProjects`, add a file): the state becomes Broken and Repair merges the file onto the stick and restores the link.
- [ ] Gradle target with a daemon running: "Stop Gradle daemons" clears the failure; simulator target with a booted simulator: "Shut down simulators" clears it.
- [ ] Stop during a copy: the row shows "Stopped", the source is untouched and no copy remains on the stick.

## Task 24

- [ ] Settings: set the low space threshold above the current free space (or lower the free space on a test volume). One "Your disk is almost full" notification appears, with the free space and the startup disk name; it does not repeat on the next 60 s refresh.
- [ ] Unplug the USB stick that holds a relocation: a "<drive> disconnected" notification appears ("N relocated folders are unavailable until you reconnect it.") and the menu bar icon shows the warning triangle. Replugging clears the triangle within 5 s.
- [ ] Click each notification: the main window opens on the right screen (low space on Overview, unplug on Drives), also when the window was closed and the app was only in the menu bar.
- [ ] With VoiceOver, the menu bar item reads "Headroom", or "Headroom, warning" while the triangle shows.
- [ ] Eject a drive that holds relocations from Headroom: no "disconnected" notification; unplugging it does post one.

## Task 25

Running `defaults delete io.github.hrvojebencik.headroom settings` resets your own Headroom settings (project folders, thresholds); note them first.

- [ ] After `defaults delete io.github.hrvojebencik.headroom settings`, launching shows the "Welcome to Headroom" window (560 × 420, not resizable) in front, with the Dock icon visible. Done closes it and opens the main window; relaunching does not show it again.
- [ ] Step 2: "Open System Settings" opens Privacy & Security → Full Disk Access. Turn Headroom on: "Access granted" appears within 2 s and Continue enables. Skip works without access.
- [ ] Step 3: the Launch at login toggle is off at first. Turning it on adds Headroom under System Settings → General → Login Items; turning it off removes it. Switch it off in System Settings, reopen Settings: the toggle follows.
- [ ] Settings (⌘,): General, Projects and History tabs. The low space stepper stops at 5 and 200 GB; the stale stepper stops at 7 and 365 days. Quit and relaunch: values persist.
- [ ] Projects: + then choosing your home folder, `~/Documents` or `~/Library` shows an alert and adds nothing. Choosing a throwaway folder adds it as "~/…". Choosing it again adds nothing. − removes the selected folder.
- [ ] Changing the stale threshold changes the next scan's project findings (a project 20 days old appears at 7 days, not at 30).
- [ ] History → Delete history…: the dialog has a red "Delete History" and Cancel; confirming empties the History screen.

## Final review fixes

- [ ] On a signed build, empty a Trash that holds only a test file via Headroom: it works and macOS asks for Automation permission once.
- [ ] Start moving a large throwaway folder to a test drive, then press ⌘Q (or Quit in the menu bar panel): an alert "Headroom is moving or cleaning files. Quit anyway?" appears with "Keep Working" as the default button. Return keeps the move running.
- [ ] Repeat and click "Stop and Quit": Headroom quits within about a minute; on the next launch the throwaway folder is a real folder in its original place, with no `.headroom-backup` beside it and no copy left on the drive.
- [ ] Start a clean of several throwaway findings and quit with "Stop and Quit": the current item finishes, the rest are not removed, and History shows the run after relaunch.
- [ ] Quitting with nothing running quits at once, with no alert.

## Full Disk Access onboarding (0.1.1)
- [x] Launch the signed app with `open -a Headroom --args --onboarding`, go to the Full Disk Access step.
- [x] Without access: Continue is disabled and the Headroom icon tile is shown.
- [ ] Drag the icon tile onto the Full Disk Access list in System Settings: Headroom is added to the list.
- [x] Turn Headroom on: within a few seconds (or after Quit & Reopen, if macOS asks) the step shows "Access granted" and Continue is enabled.
