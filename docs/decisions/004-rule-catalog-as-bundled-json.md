# 004: Rule catalog as bundled JSON

Status: approved, 2026-11-26

## Context
The list of cleanable locations grows with every tool developers use, and the project is open source.

## Options considered
1. Rules as Swift code. Type-checked; contributors need to read Swift.
2. Rules as a bundled JSON file validated by a test. Easy to review and extend through pull requests.
3. Rules downloaded at runtime. Updates without releases; adds a network dependency and a remote attack surface.

## Choice
Option 2.

## Reason
A JSON entry is easy for any developer to propose and review.
A test validates every rule, and bundling it inside the signed app keeps rules out of reach of tampering.

## Consequences
New rules ship only with new releases.
The rule model and the JSON schema test change together.
