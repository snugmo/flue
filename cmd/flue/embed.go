package main

import (
	_ "embed"
)

// flueBrokerBin is the full flue-broker binary, embedded verbatim from
// cmd/flue/flue-broker.bin, which the build must produce by building
// flue-broker first (a missing file fails the compile with "no matching
// files found" — a deliberate hard failure). go:embed stores the bytes
// untransformed, so the embedded copy is identical to the built broker.
//
// See docs/embedded-broker.md for the build stages, the attestation
// story, and the injection mechanics.
//
//go:embed flue-broker.bin
var flueBrokerBin []byte

// flueBrokerBundle is the sigstore bundle (cosign signature, signing
// certificate, chain) for flueBrokerBin, embedded verbatim from
// cmd/flue/flue-broker.sigstore.json: the release workflow's signed
// bundle, a locally signed one, or the committed placeholder template
// (flagged as unverifiable by flue broker sigstore-bundle). Together
// with the binary it lets an extracted broker be verified offline.
//
// See docs/embedded-broker.md.
//
//go:embed flue-broker.sigstore.json
var flueBrokerBundle []byte
