# 013: Custom sheet for permanent deletion and Empty Trash

Status: approved, 2026-11-28

## Context
A macOS confirmation dialog is backed by NSAlert, and its default button for Return could not be verified.

## Options considered
1. `.confirmationDialog` with Cancel marked default. Standard look; Return behaviour unverifiable.
2. A small custom sheet where Return and Esc cancel and the destructive button has no shortcut. Deterministic; slightly non-standard.

## Choice
Option 2.

## Reason
A destructive action must never run from a stray Return key.

## Consequences
Every path to permanent deletion requires an ID set confirmed in this sheet, including Retry.
