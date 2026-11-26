# 010: XcodeGen project definition

Status: approved, 2026-11-26

## Context
Open source contributors edit the project file, and `.xcodeproj` files cause merge conflicts.

## Options considered
1. Commit the `.xcodeproj`. No extra tool; frequent conflicts.
2. Commit `project.yml` and generate the project with XcodeGen. Readable diffs; contributors install XcodeGen.

## Choice
Option 2.

## Reason
`project.yml` is short and readable in review, and XcodeGen installs with one Homebrew command.

## Consequences
`make project` generates the project. CI installs XcodeGen before building.
