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
- **Signing is co-located with the build.** The cosign keyless signing
  runs in the same job as the build, with the OIDC token in scope for
  the build steps. L3 wants the provenance-signing identity isolated
  from the user-controlled build steps.

There is also a completeness gap that L3 verification would expose:
the builds are **not reproducible** (no `-trimpath`, no pinned build
timestamps), so a third party cannot rebuild a release and confirm the
bytes. That does not block the L2 claim, but it weakens the "tamper
resistance during the build" that L3 is about.

## Migration plan to Build L3

The canonical GitHub Actions path to L3 is the
[`slsa-github-generator`](https://github.com/slsaproject/slsa-github-generator)
reusable workflow: the build definitions are separate, versioned, and
the provenance is generated and signed by the generator in a way
isolated from the caller's build steps. Migrating means restructuring
`release.yaml` around it. Concretely:

1. **Move the image build to `slsa-github-generator`.** Instead of the
   inline `docker/build-push-action` steps, call the generator's
   container workflow so the build is parameterized and the provenance
   comes from the hardened builder. This is the largest change: the
   current per-architecture build-context trick (each arch's image
   embeds its own signed broker bundle) does not map onto the
   generator's single-input model directly, so the broker-signing flow
   has to be reworked — most likely by signing the brokers in a
   separate trusted job and feeding the bundles in as build inputs.

2. **Separate signing from the build.** Broker signing, image
   signing, and provenance generation should each run in a job whose
   steps the build cannot influence, so the OIDC identities used for
   signing are not reachable from user-controlled build steps. The
   generator handles provenance; the cosign image/broker signing would
   move to dedicated trusted jobs.

3. **Make the builds reproducible** so L3 verification is meaningful:
   add `-trimpath`, pin build timestamps (`-buildvcs=false` or a fixed
   `SOURCE_DATE_EPOCH`), and confirm two builds of the same commit
   produce identical digests. The existing byte-identity verify steps
   (embedded broker == exported broker == signed bundle) must still
   pass after this change — they are the regression test for it.

4. **Verify against expectations.** L3 is only real if consumers can
   check the artifact against what a correct build looks like. With
   `slsa-github-generator` the provenance carries the generator's
   builder identity; the `verify` job would pin to *that* identity
   (alongside the repo), and `slsa-verifier` can check the build level
   programmatically.

### Effort and risk

- Steps 2–3 are moderate and independently valuable (reproducible
  builds and secret isolation improve integrity even without the full
  generator migration).
- Step 1 is the heavy lift: reworking the per-arch broker-bundle
  injection to fit the generator's model, and re-validating the whole
  byte-identity chain. It changes the release bytes, so it must land
  with the reproducible-build work and a full re-verification.

Recommendation: treat L3 as a deliberate project, not a flag flip. The
current setup is already well past L2 and the verify job enforces it on
every release; the migration is a restructure of `release.yaml` worth
doing on its own branch with the byte-identity checks as the gate.