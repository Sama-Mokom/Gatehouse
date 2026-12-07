# ADR 0001: Record architecture decisions

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

The value of this repository is the reasoning behind the delivery contract, not
just the YAML. Reviewers need to see why a constraint exists, what it prevents,
and which alternatives were rejected. A single long document tends to be
rewritten when one decision changes.

## Decision

Record one decision per file under `docs/adr/`, numbered, with status, context,
decision, consequences, and alternatives. Link to an ADR from code, workflows,
and the documents that depend on it. A behavior change that alters a contract
includes an ADR update in the same review.

## Consequences

- A reviewer can disagree with one decision and cite it precisely.
- The ADRs are part of the change, so they are reviewed like code.
- Some duplication with `docs/review/tradeoffs.md` is intentional: ADRs state
  decisions; the tradeoffs document compares options across the system.

## Alternatives considered

- **Only a design doc.** It drifts and becomes a narrative of the current state.
- **Only commit messages.** Useful, but not discoverable from the code.
- **A wiki.** Outside the review diff and easy to leave stale.
