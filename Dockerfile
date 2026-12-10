# syntax=docker/dockerfile:1
# THIS REPOSITORY'S ONE PRODUCT: the worker image this cluster's agent-swarm pools run.
# The decision it implements is ADR-0069 in `2017fighting/home-ops`; that ADR is the "why",
# this file is the "what". Read it before changing anything here.
#
# THE BASE IS UPSTREAM'S PUBLISHED WORKER IMAGE, and it is the FULL target (`worker-full`,
# tagged without a suffix). `:slim` drops the build toolchain, Playwright Chromium +
# agent-browser, the postgres/redis servers, glab and vim — the ux and coder pools need
# those, so the slim tag is not a smaller answer to the same question, it is a different
# image. The tag is a RENOVATE PIN (dockerfile manager, datasource docker): an upstream
# release opens a PR here, and the rebuild that follows is what gets deployed.
#
# EVERY TOOL BELOW IS PINNED TWICE — a version and a SHA-256 — and both are Renovate's
# (`renovate.json`'s `# renovate:` comment manager reads the ARG line under each comment).
# The versions are BARE (no leading `v`) because upstream's tags disagree about the prefix
# and the URL is the one place that knows which is which. There is no apt in this file on
# purpose: Ubuntu 24.04's `yq` is the Python reimplementation with jq-expression semantics
# (a different CLI, not an older one) and its `fd-find` installs a binary called `fdfind`,
# so the two packages doing what a reader expects would each need a shim. A static binary
# from the release page needs neither, and carries a checksum that apt does not.
#
# AMD64 ONLY, and that is a measurement rather than a default: all three nodes are Talos
# `metal-amd64` nodes, so a second architecture would buy two more SHAs per tool and a
# build matrix nobody pulls. Adding arm64 means adding a `_SHA256_ARM64` per tool beside
# the existing one and a `TARGETARCH` case, exactly as upstream's own Dockerfile.worker does.
FROM ghcr.io/desplega-ai/agent-swarm-worker:2.18.1

USER root

# --- mise: the per-project toolchain runner (rust/go/java/terraform pins come from here) ---
# renovate: datasource=github-releases depName=jdx/mise
ARG MISE_VERSION=2026.12.6
ARG MISE_SHA256=439de81e1c603643c144cb74b81bf5655b5211086e9480470c236d341bf0f070
RUN curl -fsSL -o /tmp/mise \
      "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-x64-musl" \
    && echo "${MISE_SHA256}  /tmp/mise" | sha256sum -c - \
    && install -m 0755 /tmp/mise /usr/local/bin/mise \
    && rm /tmp/mise

# --- uv: the python resolver/installer; `.python-version` + `pyproject.toml` are its inputs ---
# renovate: datasource=github-releases depName=astral-sh/uv
ARG UV_VERSION=0.13.14
ARG UV_SHA256=926d1122d4033fc7ff0d710d65430d98fdb2fad1fd527ee7fb78ad244910a271
RUN curl -fsSL -o /tmp/uv.tar.gz \
      "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-musl.tar.gz" \
    && echo "${UV_SHA256}  /tmp/uv.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/uv.tar.gz --no-same-owner -C /tmp \
    && install -m 0755 /tmp/uv-x86_64-unknown-linux-musl/uv /usr/local/bin/uv \
    && install -m 0755 /tmp/uv-x86_64-unknown-linux-musl/uvx /usr/local/bin/uvx \
    && rm -rf /tmp/uv.tar.gz /tmp/uv-x86_64-unknown-linux-musl

# --- direnv: INSTALLED, NOT HOOKED (ADR-0069) ---
# A shell hook turns any cloned repository's `.envrc` into code that runs on `cd`, and
# these pools include agents that read arbitrary web pages. The binary is here so an agent
# that means it can run `direnv exec .`; nothing in this image evaluates a `.envrc` on its
# own, and the pool's shell profile must not be changed to do it either.
# renovate: datasource=github-releases depName=direnv/direnv
ARG DIRENV_VERSION=2.38.2
ARG DIRENV_SHA256=148820a187930d36ca6a204504e5cdb30d8396cd1a97e64c3b3f10d793c11247
RUN curl -fsSL -o /tmp/direnv \
      "https://github.com/direnv/direnv/releases/download/v${DIRENV_VERSION}/direnv.linux-amd64" \
    && echo "${DIRENV_SHA256}  /tmp/direnv" | sha256sum -c - \
    && install -m 0755 /tmp/direnv /usr/local/bin/direnv \
    && rm /tmp/direnv

# --- fd: the release asset's binary is already named `fd` (the apt package is not) ---
# renovate: datasource=github-releases depName=sharkdp/fd
ARG FD_VERSION=10.5.2
ARG FD_SHA256=7e2d07fa2b8807642aaec67b7e2972a9fbe4db26fcb340a7372392db42b26694
RUN curl -fsSL -o /tmp/fd.tar.gz \
      "https://github.com/sharkdp/fd/releases/download/v${FD_VERSION}/fd-v${FD_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
    && echo "${FD_SHA256}  /tmp/fd.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/fd.tar.gz --no-same-owner -C /tmp \
    && install -m 0755 "/tmp/fd-v${FD_VERSION}-x86_64-unknown-linux-musl/fd" /usr/local/bin/fd \
    && rm -rf "/tmp/fd.tar.gz" "/tmp/fd-v${FD_VERSION}-x86_64-unknown-linux-musl"

# --- rg: ripgrep. The base image already ships ONE `rg` at
# /opt/cursor-sdk/platform/bin/rg (cursor-sdk's helper, reached through CURSOR_RIPGREP_PATH,
# not through PATH). Ours lands in /usr/local/bin, which is earlier on PATH, so `rg` in an
# agent shell is this one — the pinned release, not a subcomponent of a harness SDK.
# renovate: datasource=github-releases depName=BurntSushi/ripgrep
ARG RG_VERSION=16.0.0
ARG RG_SHA256=54268ab4643c00a290a29b0086066d64b3f56236dd805ec64629a86f9bd29fd0
RUN curl -fsSL -o /tmp/rg.tar.gz \
      "https://github.com/BurntSushi/ripgrep/releases/download/${RG_VERSION}/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
    && echo "${RG_SHA256}  /tmp/rg.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/rg.tar.gz --no-same-owner -C /tmp \
    && install -m 0755 "/tmp/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl/rg" /usr/local/bin/rg \
    && rm -rf "/tmp/rg.tar.gz" "/tmp/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl"

# --- yq: mikefarah's Go yq, NOT the Python one Ubuntu ships under the same name ---
# renovate: datasource=github-releases depName=mikefarah/yq
ARG YQ_VERSION=4.54.3
ARG YQ_SHA256=129534601871538efe0ba4c5e62a34fb1d5f469bcb975c4fddeb467d82974973
RUN curl -fsSL -o /tmp/yq \
      "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_amd64" \
    && echo "${YQ_SHA256}  /tmp/yq" | sha256sum -c - \
    && install -m 0755 /tmp/yq /usr/local/bin/yq \
    && rm /tmp/yq

# --- kubectl: the clients move here from home-ops' initContainer (ADR-0070 amending ADR-0067) ---
# `COPY --from` an image, not a download: `alpine/k8s` is the one source home-ops already
# trusted for this binary, its tag IS the cluster's SERVER minor, and copying at build time
# removes both a 322MB image pull per node and an initContainer + emptyDir from every pool
# pod. ⚠️ THE TAG MUST TRACK `terraform/variables.tf`'s `k8s_version` IN home-ops: a cluster
# minor upgrade is now a rebuild of this image as well, and that step is recorded in
# `docs/agents/commands.md` there. Renovate cannot see the coupling — nothing here knows
# what the cluster runs.
COPY --from=docker.io/alpine/k8s:1.35.10 /usr/bin/kubectl /usr/local/bin/kubectl

# Fail the BUILD, not the agent, if a tool did not land or cannot execute. A missing binary
# is otherwise silent: the pool boots, the harness runs, and a task quietly takes the
# slow path because `fd` was never there.
RUN set -eux; \
    for tool in mise uv uvx direnv fd rg yq kubectl; do command -v "$tool"; done; \
    kubectl version --client; \
    mise --version; uv --version; direnv version; fd --version; rg --version | head -n1; yq --version

# --- commit identity, per forge (ADR-0071 in home-ops) -----------------------
# WHY A PATCH AND NOT A COPY: `/docker-entrypoint.sh` is upstream's file, ~1250 lines, and
# almost none of it is ours. A COPY would freeze it at the pinned base tag and silently drop
# every entrypoint fix a later release ships; a patch fails the BUILD the moment the base
# moves under it, and that failure is the reminder to re-derive the hunk — which is how the
# `-rN` bump after an upstream release already works.
#
# WHAT IT CHANGES: the entrypoint gave each pod ONE commit identity — the first forge whose
# credentials it found — and pinned it in `GIT_AUTHOR_*` / `GIT_COMMITTER_*`. A pool that a
# task points at a personal GitHub repo and a company GitLab repo therefore attributed both
# to whichever account booted first: the work address on a personal repository, or the
# reverse. The patch makes the GitHub identity the pod default and gives every other
# configured forge an `includeIf "hasconfig:remote.*.url:<host>/**"` fragment, so GIT picks
# the identity per REPOSITORY from its remote URL — the same mechanism a workstation uses
# with `includeIf "gitdir:~/work/"`, and the only one that can serve both in one pod.
# The exported pair goes with it: an environment identity outranks every gitconfig, so
# nothing per-repository can apply while it is set.
COPY patches/0001-per-forge-git-identity.patch /tmp/
RUN cd / && git apply --verbose /tmp/0001-per-forge-git-identity.patch \
    && bash -n /docker-entrypoint.sh \
    && grep -q '^swarm_git_identity() {' /docker-entrypoint.sh \
    && ! grep -q 'export GIT_AUTHOR_EMAIL' /docker-entrypoint.sh \
    && rm /tmp/0001-per-forge-git-identity.patch

# HOME, WORKDIR and USER stay as the base image left them: the entrypoint runs as root
# (it chowns /workspace, writes /etc/gitconfig and /workspace/.mcp.json), then drops to the
# `worker` user via gosu. Nothing here changes that contract, and nothing here writes into
# /home/worker — a file added there would be shadowed at runtime by the image's own copy
# only until someone mounts over it, and would cost a layer for nothing.
WORKDIR /workspace
USER root
