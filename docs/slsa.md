# SLSA build level

What the release supply chain guarantees today, against the
[SLSA Build track](https://slsa.dev/spec/v1.0/levels), and what a
migration to the next level would require.

The releases are built by [`.github/workflows/release.yaml`](../.github/workflows/release.yaml)
on GitHub Actions hosted runners, with Sigstore keyless signing and
`actions/attest` provenance. The verify commands live in the
[README's release section](../README.md#release-image); the automated
post-release checks are the `verify` job in the same workflow.

## Current level: Build L2

SLSA Build L2 requires, on top of L1 (provenance exists describing the
build):

| L2 requirement | How this repo meets it |
| --- | --- |
| Build platform runs on dedicated infrastructure, not a workstation | GitHub Actions **hosted** runners: ephemeral VMs provisioned per job, destroyed afterwards. |
| Provenance tied to that infrastructure through a digital signature | `actions/attest` signs the provenance with a short-lived Sigstore certificate minted from the job's OIDC token; the certificate's identity is the release workflow file at the pushed ref. |
| Downstream verification validates the authenticity of the provenance | `gh attestation verify` (README + the `verify` job) checks the attestation's signature, the repo, and the signer workflow — not just the predicate contents. |

L1 is met as well: provenance exists for the manifest list, each
per-architecture image, each release binary, and each broker, plus a
CycloneDX SBOM attestation for the images and the binaries, and a
`flue.cdx.json` SBOM published as a release asset.

### Why not L3 yet

L3 adds a **hardened build platform** on top of L2, with two controls:

1. runs cannot influence one another;
2. the secret material used to sign the provenance is not accessible to
   the user-defined build steps.

GitHub Actions hosted runners already satisfy (1) — each job is an
ephemeral, isolated VM. The repo does **not** satisfy (2) in the way
L3 intends, for two reasons:

- **The build logic is inline and user-influenced.** The `docker
  buildx build`, broker export, and signing steps all live in
  `release.yaml` itself. A change to that file changes the build, so
  the build is not a fixed, parameterized process the producer cannot
  alter per-build. L3 wants the build driven by a hardened builder the
  producer does not hand-modify.
- **Signing is co-located with the build, in the same repository.**
  The cosign keyless signing runs in the same job — and the same file
  (`release.yaml`) — as the build, with the OIDC token in scope for the
  build steps. L3 wants the provenance-signing identity isolated from
  the user-controlled build steps. Moving the signing to a separate
  *job* in the same file is **not** enough: whoever can push a commit
  to `main` can edit `release.yaml` itself and add a step that
  exfiltrates the token or alters the signing. The separation only
  means something if the signer's code lives in a **separate trust
  domain** the build repo's contributors cannot write to — see the
  migration plan below.

The reproducibility gap that L3 verification would otherwise expose is
**closed**: the builds now use `-trimpath -buildvcs=false`, so two
builds of the same source produce identical bytes and a third party can
rebuild a release and confirm the digest (verified — see the commit
that added the flags). What remains for L3 is the trust-domain
separation of the signer, below.

## Migration plan to Build L3

The defining requirement is **step 1 below**: the signer must live in a
separate trust domain the build cannot write to. Step separation within
one file is not enough — see the "Why not L3 yet" section.

> **Tooling note (as of 2026-12):** the historic path to L3 on GitHub
> Actions was [`slsa-github-generator`](https://github.com/slsa-framework/slsa-github-generator),
> but OpenSSF has **deprecated it and `slsa-verifier`** (no longer
> actively maintained since 2026-08; the generator repo is archived).
> The successors are the **attester's reusable workflow** in
> [`slsa-framework/actions`](https://github.com/slsa-framework/actions)
> and the [new verifier](https://github.com/slsa-framework/verifier).
> The attester's model actually fits flue *better* than the old
> generator did: you **keep your own build** and the artifacts it
> uploads are attested automatically, instead of having to run the
> build inside the generator's prescriptive workflow — which matters
> here, because flue's per-architecture broker-bundle injection is not
> something the old container builder could express. Do **not** adopt
> the archived generator for a new L3 migration.

Concretely:

1. **Move the signer into a separate trust domain.** This is the step
   that actually earns L3, and it is more than step separation. The
   signing/provenance code must live somewhere the build repo's
   contributors cannot write to:

   - **A separate repository** holding the signing/attestation
     workflow, with its own branch protection and maintainer set. A
     compromise of `snugmo/flue` then does *not* grant write access to
     the signer, so a source-code compromise is not a signing
     compromise. The build repo calls the signer as a reusable workflow,
     passing only the subject digest — never arbitrary code.
   - The attester's reusable workflow in `slsa-framework/actions` is
     this, ready-made: a workflow in the `slsa-framework` org that
     projects call, so the provenance is generated and signed by code
     the caller repo's contributors cannot edit. Adopting it satisfies
     this step for provenance; the cosign image/broker signing would
     move to an equivalent separate-repo signer (or stay keyless but be
     driven by a workflow the build cannot edit).

   A reusable workflow *within the same repo* (`.github/workflows/sign
   .yml` called via `workflow_call`) is a real improvement over inline
   steps — the signer becomes a distinct, versioned, pinned artifact —
   but it is **weaker** than cross-repo: the same people who can edit
   `release.yaml` can edit the signer. Treat same-repo separation as a
   stepping stone, not the L3 endpoint.

2. **Keep the custom build, attest its outputs.** With the attester's
   model flue does **not** have to move its build into someone else's
   workflow: the `docker buildx` per-architecture builds and the
   broker-bundle injection stay as they are, and the attester attests
   the artifacts the build uploads. This is why the old generator's
   "replace your build" requirement never fit flue, and why the
   successor is the right target.

3. **Make the builds reproducible** so L3 verification is meaningful —
   **done**: `-trimpath -buildvcs=false` are now in the Containerfile,
   the workflow embed-source builds, and the documented commands. Two
   builds of the same source (including a fresh `--no-cache` container
   build) produce identical bytes, and the byte-identity chain
   (embedded broker == exported broker == signed bundle) still holds.

4. **Verify against expectations.** L3 is only real if consumers can
   check the artifact against what a correct build looks like. With the
   attester the provenance carries the attester's builder identity; the
   `verify` job would pin to *that* identity (alongside the repo), and
   the new `slsa-framework/verifier` can check the build level
   programmatically. The `--signer-workflow` / `--signer-repo` flags
   are what bind verification to the trusted signer. (GitHub's own
   `gh attestation verify`, already used here, remains a fine
   consumer-side check for a GitHub-only project.)

### Effort and risk

- **Step 3 (reproducible builds) is done** — the bytes are now
  deterministic and independently verifiable.
- **Step 1 (separate trust domain for the signer) is the crux of L3**
  and the part that needs a decision: stand up a separate signer repo
  (and protect it), or adopt the attester's reusable workflow from
  `slsa-framework/actions` and accept its cross-repo signer for
  provenance. Either way it is an organizational change (a second repo,
  its own branch protection), not just YAML.
- **Step 2 (keep the custom build) is light** under the attester's
  model — the build stays as it is and only the attestation moves out.
  This is the opposite of the old generator, which forced the build
  into its workflow and would have been a heavy, risky rework of the
  broker-injection chain.

Recommendation: treat L3 as a deliberate project, not a flag flip. The
current setup is already well past L2 and the verify job enforces it on
every release. The reproducible-builds prerequisite is in place; what
remains is the trust-domain separation of the signer (step 1), which is
the real L3 work. Do it on its own branch with the byte-identity checks
as the gate, and target the attester (`slsa-framework/actions`) rather
than the deprecated generator.