# 006: Prefer each tool's own cleanup command

Status: approved, 2026-11-26

## Context
Some tools keep state about their data, such as simulator runtimes, the pnpm store, Homebrew, Go modules and Docker.

## Options considered
1. Delete their folders directly. Uniform; can leave the tool's own records inconsistent.
2. Run the tool's cleanup command where one exists. The tool keeps its records consistent; sizes become estimates.

## Choice
Option 2.

## Reason
Deleting simulator or Docker data behind the tool's back corrupts its state.
The tool's own command is the supported way to remove that data.

## Consequences
Command rules depend on the tool being installed and, for Docker, running.
Their sizes show as "up to".
