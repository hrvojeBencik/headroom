# 008: Measured free space change as the headline number

Status: approved, 2026-11-26

## Context
APFS clones and local snapshots share blocks, so summed finding sizes overstate what a clean run frees.

## Options considered
1. Show summed finding sizes. Simple; overstates results.
2. Show the measured change in volume free space as the headline, with summed sizes as an estimate below. Honest; the measured number trails snapshot cleanup.

## Choice
Option 2.

## Reason
Users trust a cleaner that reports what actually changed on their disk.

## Consequences
History stores both numbers.
The success criterion uses the measured number.
