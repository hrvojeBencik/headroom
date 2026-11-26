# 001: Native SwiftUI app

Status: approved, 2026-11-26

## Context
The owner asked for an app that follows Apple's design guidelines and uses native components, with a menu bar item.

## Options considered
1. Native SwiftUI app with a separate `HeadroomKit` package. Best fit for Apple guidelines; new language for the owner.
2. SwiftUI app plus a command-line interface from day one. Scriptable; a larger first version.
3. Flutter for macOS. Known to the owner; draws its own components and needs workarounds for the menu bar and disk access.
4. Electron or Tauri. Not native; uses more memory than an app that frees disk space should.

## Choice
Option 1.

## Reason
Only native SwiftUI gives Apple's own components and a light menu bar item.
Keeping logic in `HeadroomKit` makes it testable and keeps a later command-line interface cheap.

## Consequences
The owner reads Swift instead of Dart.
A command-line interface is revisited after version 1 ships.
