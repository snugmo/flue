# flue — a narrow channel from your host's SSH agent into a container
#
# The flue image, in one multi-stage build: broker → flue-broker (a
# FROM scratch image with the single broker binary, the release
# workflow's attestation input and the file the flue build embeds) →
# build → final (FROM scratch: /flue as the entrypoint). Every stage
# compiles for exactly one target platform.
#
# Full rationale for the stage layout, the platform builtins, the
# GOVERSION pin, and the sigstore-bundle embed source: docs/build.md.
#
# Build (local dev — the README Build section has the full form):
#   buildah build --isolation chroot --layers --format docker \
#     --build-arg VERSION=<tag> \
#     -t <image> -f Containerfile .
#
# Usage (the entrypoint is /flue, so the subcommand and its arguments
# go straight after the image):
#   podman run --rm <image> version
#   podman run --rm <image> \
#     --allow-all debug -- podman exec \
#     --preserve-fds 1 \
#     -e SSH_AUTH_SOCK=/tmp/flue.sock \
#     <target> flue-broker -sock /tmp/flue.sock

# Platform builtins, declared at global scope with no default: a
# default on any of these would override the per-platform value,
# which both BuildKit and buildah only populate for ARGs without
# one. GOVERSION is a regular (non-platform) arg with a default:
# floating for local builds, pinned by the release workflow.
ARG TARGETPLATFORM
ARG BUILDPLATFORM
ARG TARGETOS
ARG TARGETARCH
ARG GOVERSION=1.27

# The broker stage is pinned to the build platform (${BUILDPLATFORM})
# and cross-compiles for its own target platform (Go cross-compiles
# natively with CGO_ENABLED=0), so a multi-arch build never needs
# QEMU: the compiler runs natively on whichever host the build runs
# on — the release workflow's amd64 runner, or an amd64 or arm64
# dev host.
FROM --platform=${BUILDPLATFORM} golang:${GOVERSION} AS broker
ARG VERSION=latest
ARG TARGETOS
ARG TARGETARCH
WORKDIR /build
COPY go.mod go.sum ./
RUN go mod download
COPY cmd/ cmd/
# One fully static broker for this build's target platform (GOOS and
# GOARCH from the $TARGETOS/$TARGETARCH builtins); the scratch image
# below is its single origin, which the flue build stage consumes as
# its go:embed source and the release workflow exports, attests, and
# signs.
#
# -trimpath -buildvcs=false make the build reproducible: the bytes
# depend only on the source and the stamped VERSION, not on the
# build host's absolute paths or the git state. Both go build lines
# below use the same flags, so the exported/signed broker and the
# embedded one stay byte-identical.
RUN set -eu; CGO_ENABLED=0 GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" go build -trimpath -buildvcs=false -ldflags="-s -w -X main.version=${VERSION}" -o flue-broker ./cmd/flue-broker

# One FROM scratch image with the target platform's single broker
# binary (mode 0755, as the go build left it). In a buildx
# multi-arch build this is one image per platform: each platform's
# chain compiles its own broker here. From scratch, so no
# base-image metadata to reconcile; intermediates only — the final
# stage below is the last stage and never becomes an image.
# Absolute --from paths: buildah resolves them from the stage's
# filesystem root, BuildKit from its WORKDIR — both agree on /build.
FROM scratch AS flue-broker
COPY --chown=0:0 --from=broker /build/flue-broker /flue-broker

# The flue build stage is pinned to the build platform
# (${BUILDPLATFORM}) and cross-compiles for its own target platform
# (native Go cross-compilation), so a multi-arch build never needs
# QEMU: each platform's flue binary is compiled natively by that
# platform's instance of this stage.
FROM --platform=${BUILDPLATFORM} golang:${GOVERSION} AS build
ARG VERSION=latest
ARG TARGETOS
ARG TARGETARCH
WORKDIR /build
COPY go.mod go.sum ./
RUN go mod download
COPY cmd/ cmd/
# The embed source comes from the flue-broker stage above, not from
# this stage's own build. Both hops are deliberate hard failures — the
# COPY fails if the stage file is missing, and go:embed fails with
# "no matching files found" — so a flue built without its broker is
# never produced silently. The destination is relative to WORKDIR
# (both builders agree on WORKDIR for destinations), onto the
# go:embed path.
COPY --from=flue-broker /flue-broker cmd/flue/flue-broker.bin
# The broker's sigstore bundle (the second go:embed source, see
# cmd/flue/embed.go): the COPY of cmd/ above already brought in the
# context's cmd/flue/flue-broker.sigstore.json when one is present, so
# this cp -n only fills the embed path when no signed bundle exists —
# go:embed never sees a missing file.
RUN cp -n cmd/flue/flue-broker.sigstore.json.placeholder cmd/flue/flue-broker.sigstore.json
RUN set -eu; CGO_ENABLED=0 GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" go build -trimpath -buildvcs=false -ldflags="-s -w -X main.version=${VERSION}" -o flue ./cmd/flue

# The final stage: FROM scratch, one static binary at the root — each
# platform's instance takes that platform's build stage output.
FROM scratch
# Stamped into the OCI well-known labels below (the binary already
# carries the version, stamped by the build stage).
ARG VERSION=latest
ARG REVISION=unknown
ARG CREATED=
# --chown=0:0 (numeric, not "root":root) because scratch has no
# /etc/passwd to resolve a name; 0:0 is the only meaningful
# ownership, and with no USER instruction the process runs as uid 0
# anyway.
# Absolute path: buildah resolves --from sources from the stage's
# filesystem root, while BuildKit uses the stage's WORKDIR; both
# agree on an absolute one.
COPY --chown=0:0 --from=build /build/flue /flue

# The binary is the whole image.
ENTRYPOINT ["/flue"]

# No base image, so no org.opencontainers.image.base.* label.
LABEL org.opencontainers.image.title="flue" \
      org.opencontainers.image.description="Filtered SSH agent bridge from host to container via SCM_RIGHTS control channel" \
      org.opencontainers.image.authors="Joakim Nohlgård" \
      org.opencontainers.image.vendor="Snugmo" \
      org.opencontainers.image.licenses="AGPL-3.0" \
      org.opencontainers.image.url="https://github.com/snugmo/flue" \
      org.opencontainers.image.documentation="https://github.com/snugmo/flue" \
      org.opencontainers.image.source="https://github.com/snugmo/flue.git" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${CREATED}" \
      io.openshift.tags="dev,ssh,agent,proxy"
