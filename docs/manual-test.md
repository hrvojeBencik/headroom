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
- [ ] The "Clean <size>" total matches the sum of the checked rows and is disabled when nothing is checked. Do not click it yet (wired in Task 14).
- [ ] Select rows and press Space: all selected rows toggle together.
- [ ] A "Needs access" row shows "Open Settings…", which opens Full Disk Access; a Docker row without Docker running shows "Start Docker to measure"; both rows have disabled, unchecked boxes.
- [ ] Paths show "~" for the home folder; command rows show the command in monospaced text and "Run".
- [ ] A scan with no findings shows "Nothing to clean".
