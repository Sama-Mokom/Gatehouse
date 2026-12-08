# Architecture decision records

| # | Decision | Status |
|---|---|---|
| [0001](0001-record-architecture-decisions.md) | Record architecture decisions | Accepted |
| [0002](0002-build-once-promote-by-digest.md) | Build once, promote by digest | Accepted |
| [0003](0003-immutable-sha-tags-plus-digest-verification.md) | Immutable SHA tags plus digest verification | Accepted |
| [0004](0004-release-manifest-is-the-deploy-contract.md) | The release manifest is the deploy contract | Accepted |
| [0005](0005-one-build-recipe-two-permission-wrappers.md) | One build recipe, two permission wrappers | Accepted |
| [0006](0006-four-identities-oidc-only.md) | Four identities, OIDC only | Accepted |
| [0007](0007-fixed-ssm-document-and-host-script.md) | A fixed SSM document and host script | Accepted |
| [0008](0008-manual-approval-gated-deployment.md) | Manual, approval-gated deployment | Accepted |
| [0009](0009-runtime-configuration-instead-of-build-time-secrets.md) | Runtime configuration instead of build-time secrets | Accepted |
| [0010](0010-two-scan-cadences.md) | Two scan cadences: gate and watch | Accepted |
| [0011](0011-verify-release-identity-end-to-end.md) | Verify release identity end to end | Accepted |
| [0012](0012-no-automatic-rollback-after-migration.md) | No automatic rollback after a migration | Accepted |
| [0013](0013-reproducibility-verified-by-double-build.md) | Reproducibility verified by a double build | Accepted |
| [0014](0014-cloudformation-for-reference.md) | CloudFormation for the reference implementation | Accepted |
| [0015](0015-demo-app-small-and-replaceable.md) | The demo app is deliberately small and replaceable | Accepted |

A decision that changes a contract is updated in the same change as the code.
