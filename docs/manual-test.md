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
