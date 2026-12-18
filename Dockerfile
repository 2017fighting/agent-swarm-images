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
# EVERY TOOL BELOW IS PINNED ONCE — a bare version on an ARG line under a `# renovate:`
# comment — and that pin is Renovate's (`renovate.json5`'s `# renovate:` customManager).
# The versions are BARE (no leading `v`) because upstream's tags disagree about the prefix
# and the URL is the one place that knows which is which. No SHA-256 is pinned: the checksum
# ARGs were removed 2026-12-17 so Renovate's auto-merged version bumps build without a human
# pasting a new checksum in. There is no apt in this file on purpose: Ubuntu 24.04's `yq` is
# the Python reimplementation with jq-expression semantics (a different CLI, not an older
# one) and its `fd-find` installs a binary called `fdfind`, so the two packages doing what a
# reader expects would each need a shim. A static binary from the release page needs
# neither.
#
# AMD64 ONLY, and that is a measurement rather than a default: all three nodes are Talos
# `metal-amd64` nodes, so a second architecture would buy another release asset per tool and a
# build matrix nobody pulls. Adding arm64 means adding an arm64 asset per tool and a
# `TARGETARCH` case, exactly as upstream's own Dockerfile.worker does.
FROM ghcr.io/desplega-ai/agent-swarm-worker:2.19.6

USER root

# --- mise: the per-project toolchain runner (rust/go/java/terraform pins come from here) ---
# renovate: datasource=github-releases depName=jdx/mise
ARG MISE_VERSION=2026.12.10
RUN curl -fsSL -o /tmp/mise \
      "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-x64-musl" \
    && install -m 0755 /tmp/mise /usr/local/bin/mise \
    && rm /tmp/mise

# --- uv: the python resolver/installer; `.python-version` + `pyproject.toml` are its inputs ---
# renovate: datasource=github-releases depName=astral-sh/uv
ARG UV_VERSION=0.13.17
RUN curl -fsSL -o /tmp/uv.tar.gz \
      "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-musl.tar.gz" \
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
RUN curl -fsSL -o /tmp/direnv \
      "https://github.com/direnv/direnv/releases/download/v${DIRENV_VERSION}/direnv.linux-amd64" \
    && install -m 0755 /tmp/direnv /usr/local/bin/direnv \
    && rm /tmp/direnv

# --- fd: the release asset's binary is already named `fd` (the apt package is not) ---
# renovate: datasource=github-releases depName=sharkdp/fd
ARG FD_VERSION=10.5.2
RUN curl -fsSL -o /tmp/fd.tar.gz \
      "https://github.com/sharkdp/fd/releases/download/v${FD_VERSION}/fd-v${FD_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
    && tar -xzf /tmp/fd.tar.gz --no-same-owner -C /tmp \
    && install -m 0755 "/tmp/fd-v${FD_VERSION}-x86_64-unknown-linux-musl/fd" /usr/local/bin/fd \
    && rm -rf "/tmp/fd.tar.gz" "/tmp/fd-v${FD_VERSION}-x86_64-unknown-linux-musl"

# --- rg: ripgrep. The base image already ships ONE `rg` at
# /opt/cursor-sdk/platform/bin/rg (cursor-sdk's helper, reached through CURSOR_RIPGREP_PATH,
# not through PATH). Ours lands in /usr/local/bin, which is earlier on PATH, so `rg` in an
# agent shell is this one — the pinned release, not a subcomponent of a harness SDK.
# renovate: datasource=github-releases depName=BurntSushi/ripgrep
ARG RG_VERSION=16.0.0
RUN curl -fsSL -o /tmp/rg.tar.gz \
      "https://github.com/BurntSushi/ripgrep/releases/download/${RG_VERSION}/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl.tar.gz" \
    && tar -xzf /tmp/rg.tar.gz --no-same-owner -C /tmp \
    && install -m 0755 "/tmp/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl/rg" /usr/local/bin/rg \
    && rm -rf "/tmp/rg.tar.gz" "/tmp/ripgrep-${RG_VERSION}-x86_64-unknown-linux-musl"

# --- yq: mikefarah's Go yq, NOT the Python one Ubuntu ships under the same name ---
# renovate: datasource=github-releases depName=mikefarah/yq
ARG YQ_VERSION=4.55.1
RUN curl -fsSL -o /tmp/yq \
      "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_amd64" \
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

# --- commit signing, one SSH key for the pod --------------------------------
# 0002 APPLIES ON TOP OF 0001: it inserts its block after swarm_git_identity(),
# in the context 0001 added, so the order in this file is the order to apply
# them. It copies the key the deployment mounts at
# /etc/agent-swarm/git-signing/ssh_signing_key to a worker-owned 0600 file
# (ssh-keygen refuses a group/world-readable key, and a mounted Secret's mode
# and owner cannot be set from the pod) and derives the .pub +
# allowed_signers from it. Configured only when the key exists: with
# commit.gpgsign=true and no usable key every `git commit` aborts instead of
# committing unsigned. No key is baked in — the Secret is the deployment's.
COPY patches/0002-git-commit-signing.patch /tmp/
RUN cd / && git apply --verbose /tmp/0002-git-commit-signing.patch \
    && bash -n /docker-entrypoint.sh \
    && grep -q '^SWARM_SIGNING_KEY_SRC=' /docker-entrypoint.sh \
    && grep -q 'git config --global gpg.format ssh' /docker-entrypoint.sh \
    && grep -q 'git config --global commit.gpgsign true' /docker-entrypoint.sh \
    && grep -q '^swarm_git_identity() {' /docker-entrypoint.sh \
    && rm /tmp/0002-git-commit-signing.patch

# HOME, WORKDIR and USER stay as the base image left them: the entrypoint runs as root
# (it chowns /workspace, writes /etc/gitconfig and /workspace/.mcp.json), then drops to the
# `worker` user via gosu. Nothing here changes that contract, and nothing here writes into
# /home/worker — a file added there would be shadowed at runtime by the image's own copy
# only until someone mounts over it, and would cost a layer for nothing.
WORKDIR /workspace
USER root
