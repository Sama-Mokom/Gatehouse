# Open questions

Real questions for a senior reviewer. Each has a concrete position to attack,
not "what do you think?".

1. **Signing and provenance depth.** Published images carry BuildKit provenance
   and an SBOM, but they are unsigned. Should the reference adopt cosign keyless
   signing and verify signatures at the host boundary, or is digest verification
   plus the OCI revision label the right stopping point for a reference? What
   would the verification policy be for an air-gapped fork?
2. **SLSA level.** The build is a single hosted workflow with a pinned action
   SHA, but there is no isolated, hermetic build environment. Is targeting a
   stated SLSA level useful here, or would it be a label the repository cannot
   honestly earn?
3. **Blue/green on one host.** The current maintenance window stops the app.
   Could a second Compose project and an Nginx upstream switch give a
   demonstration-grade blue/green with the same digest contract, without
   implying the database is safe to dual-run? Where does the complexity stop
   being worth teaching?
4. **Migration policy.** Forward-only is honest, but the design does not enforce
   expand/contract. Should the reference require a two-release migration
   convention (expand, migrate, contract) and encode it in a checklist, or is
   that an application-team concern?
5. **Multi-environment reuse.** Is copy-the-workflow-and-host the right advice
   for a second environment, or should the reference demonstrate one reusable
   deploy workflow parameterized by environment prefix? The risk of abstraction
   is an opaque OIDC subject; the risk of copying is drift.
6. **Parameter Store as release state.** At what scale does a manifest in SSM
   become the wrong store? Is there a simple artifact-registry pattern that
   keeps the same reviewability without adding a service?
7. **Scan policy and noise.** The gate ignores unfixed findings and blocks
   CRITICAL/HIGH. Is that the right severity policy for a reference, given how
   often base images carry unfixed HIGH findings? Should the scheduled scan
   include unfixed by default?
8. **Issue lifecycle.** One issue per digest is durable, but a digest changes
   every release, so old issues close and new ones open. Would a per-service
   issue with digest context in the body produce less churn without losing the
   subject identity?
9. **Reproducibility scope.** The workflow proves application-file
   reproducibility, not image reproducibility. Is that claim strong enough to
   be useful, or does it invite a critique that the name overpromises?
10. **Recovery realism.** The restore test is isolated, but the RPO/RTO numbers
    are reasoned rather than measured. What would a credible drill report look
    like for a reference: timings, data volumes, and a failure injection?
11. **Self-review and single maintainer.** The documented exception allows
    self-review. Is that acceptable for a portfolio reference, or should the
    environment require a second identity and a checkout that cannot be
    bypassed?
12. **Host update safety.** The deploy workflow never syncs host files; a
    reviewed bootstrap is the update path. Is there a safer, still-simple
    attestation (checksum in SSM, signed unit file) that would let CI prove the
    host is running the reviewed script without letting CI write it?
13. **Database availability.** The single host and single database are the
    largest availability risk. Would a managed PostgreSQL instance be a more
    honest default even for a reference, given the recovery module's effort?
14. **Wildcards.** The three documented wildcards are justified, but
    `GetCommandInvocation` on `*` remains broad. Is there a practical way to
    scope it with a session or tag condition that does not break polling?
15. **Secret scanning coverage.** Gitleaks runs with the default rules over all
    history and a small allowlist for synthetic test vectors. Should the
    reference also run the config validator's secret checks over the whole
    repository, or is that duplicate noise?
