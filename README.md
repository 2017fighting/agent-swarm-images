# agent-swarm-images

The worker image this cluster's [agent-swarm](https://github.com/desplega-ai/agent-swarm)
pools run. One product: `ghcr.io/2017fighting/agent-swarm-worker`.

The decision this repository implements — why a derived image instead of an injection
sidecar, why these six tools, why `direnv` is installed but not hooked, why kubectl moved
here — is **ADR-0070 in [`2017fighting/home-ops`](https://github.com/2017fighting/home-ops)**
(`docs/adr/0070-pools-run-a-toolbox-image.md`). That ADR is the "why"; this file is the
operating manual. The entrypoint patch (below) is **ADR-0071**,
`docs/adr/0071-the-commit-identity-is-the-repositorys.md`.

## What it is

    ghcr.io/desplega-ai/agent-swarm-worker:<upstream tag>     ← upstream worker-full (Renovate-tracked FROM)
      + mise, uv + uvx, direnv, fd, rg, yq                    ← static release binaries, version ARG only
      + kubectl                                               ← COPY --from docker.io/alpine/k8s:<cluster minor>
      + per-forge commit identity                             ← patches/0001, applied to /docker-entrypoint.sh
      + SSH commit signing                                    ← patches/0002, applied after 0001

`worker-full`, not `:slim`: the Playwright Chromium build, `agent-browser`, the build
toolchain, glab and the postgres/redis servers are what the ux and coder pools use.

## The entrypoint patch

`patches/0001-per-forge-git-identity.patch` rewrites the commit-identity section of
upstream's `/docker-entrypoint.sh`. Upstream gives a pod one identity — the first forge whose
credentials it finds — and exports it as `GIT_AUTHOR_*` / `GIT_COMMITTER_*`. This cluster
runs tasks against a personal GitHub account AND a company GitLab, sometimes in the same pod,
so the patch makes the GitHub identity the default and gives each other forge an
`includeIf "hasconfig:remote.*.url:<host>/**"` fragment: git then picks the identity per
repository from its remote URL, the way `includeIf "gitdir:~/work/"` does on a workstation.

It is a patch rather than a `COPY` of a forked entrypoint on purpose: the file is upstream's,
and a copy would freeze it at the pinned base and silently drop later entrypoint fixes. The
build applies it with `git apply` and then asserts the result (`bash -n`, the helper function
is present, the `GIT_AUTHOR_*` export is gone), so **an upstream release that moves those
lines fails the build instead of shipping a half-applied identity rule**. Re-derive the hunk
against the new base when that happens.

## The commit-signing patch

`patches/0002-git-commit-signing.patch` applies **on top of `patches/0001`** (its insertion point
is in the context 0001 adds, so the order in the `Dockerfile` is the order they must be applied).
At boot it reads the pod's mounted signing key — default
`/etc/agent-swarm/git-signing/ssh_signing_key`, overridable with
`GIT_SIGNING_KEY_FILE` — copies it to `$HOME/.ssh/agent-swarm-signing` as a `worker`-owned
0600 file, derives the `.pub` and an `allowed_signers` file from it, and sets
`gpg.format=ssh`, `user.signingkey`, `commit.gpgsign=true` and
`gpg.ssh.allowedSignersFile`. The copy exists because `ssh-keygen` refuses a key group/other
can read, and a Kubernetes Secret volume's owner and mode cannot be made `worker`/0600 from
the pod. If no key is present signing is deliberately left OFF (and any earlier boot's config
and copied key are removed): `commit.gpgsign=true` without a usable key makes every `git
commit` abort instead of committing unsigned. Per-forge signing keys, if a deployment ever
needs them, go into the `includeIf` fragment 0001 writes (`user.signingkey` there), not the
global config.

The private key lives in a SOPS-encrypted Secret in `home-ops`
(`apps/agent-swarm/agent-swarm-git-signing.sops.yaml`), mounted into every pool StatefulSet
by a postRenderer patch; the matching public key must be registered as a **Signing Key** on
the forge account (`2017fighting` on GitHub, the work account on GitLab) — a separate key
from any authentication key.

## The two version signals

| what moved | who notices | what you do |
| --- | --- | --- |
| an upstream `agent-swarm-worker` release | Renovate here (the `FROM` line) | PR auto-merges → this workflow publishes `v<new base>-r<N>` → bump `workerImage.tag` in home-ops |
| a tool release | Renovate here (the `# renovate:` ARGs) | PR auto-merges → publish → bump home-ops |
| the cluster's k8s minor | nobody — it is a manual pin | bump `docker.io/alpine/k8s:<tag>` here in the same commit as `k8s_version` in home-ops' `terraform/variables.tf`, then publish |

Renovate auto-merges **every** PR it opens, major updates included, via `automerge: true` +
`automergeType: "pr"` + `ignoreTests: true` in `renovate.json5` (the repo is private on the
free plan, so GitHub-native auto-merge is unavailable; hosted Renovate calls the merge itself
on its own run). There is no PR CI gate — the image is built only by `publish.yml` on push to
`main`, so a bump that breaks the build (e.g. `patches/0001` no longer applying to a new
upstream entrypoint) is merged first and fails the publish run. Tool pins carry a version ARG
only: the SHA-256 ARGs and checks were removed 2026-12-17 so an auto-merged version bump builds
without a human pasting a checksum. The kubectl pin is the exception and stays `enabled: false`
because it follows home-ops' `k8s_version` by hand.

## Publishing

Push to `main` (or `workflow_dispatch`) → `.github/workflows/publish.yml` reads the base tag
out of the Dockerfile, sets `v<base>-r<run number>`, refuses to overwrite an existing tag,
and pushes `linux/amd64` only (all three nodes are Talos `metal-amd64`). The trigger's path
filter names every build input — `Dockerfile`, `patches/**`, the workflow itself — because an
input left off that list is a change that merges green and publishes nothing (2026-12-10: the
trailing-slash fix to `patches/0001` did exactly that).

**`-rN` is immutable.** It is `github.run_number`, so it never repeats in this repository,
and the guard step fails the run rather than overwrite. A republished tag would leave two
nodes running different bytes under `pullPolicy: IfNotPresent`, which never re-pulls.

Because `N` is the RUN number and not a rebuild counter of one base tag, a push that does not
touch the image still spends one: merging the `actions/checkout` bump (2026-12-10) published
`v2.17.4-r2` beside the identical `v2.17.4-r1`. Those stray tags are harmless (nothing
deploys them, and they are monotonic), but they are why `-rN` should be read as "the Nth
build", not "rebuild N of this base" — which is also what `home-ops`' `-rN` versioning rule
compares.

The workflow prints the tag it published in the job summary. That string is what goes into:

```yaml
# home-ops: apps/agent-swarm/helmrelease.yaml
workerImage:
  repository: 2017fighting/agent-swarm-worker
  tag: v2.17.4-r3
```

## Local build

```sh
docker buildx build --platform linux/amd64 -t agent-swarm-worker:dev .
```

The build ends with a smoke test (`kubectl version --client`, `mise --version`, `rg --version`,
…), so a bad asset or a naming mismatch fails here instead of in a pool.

## What is deliberately absent

- **No `direnv` shell hook.** `.envrc` is code from whatever repository an agent happened to
  clone, and these pools include agents that read arbitrary web pages. `direnv exec .` is
  available; evaluating a `.envrc` on `cd` is not.
- **No apt.** Ubuntu 24.04's `yq` is the Python reimplementation (different CLI) and its
  `fd-find` installs `fdfind`. Both would need shims and neither carries a checksum.
- **No `MISE_DATA_DIR` / `UV_CACHE_DIR`.** Where an agent's toolchains and wheel cache land is
  the deployer's policy, not the image's; home-ops points both at the agent's own persistent
  `/workspace/personal/.cache/`.
- **No variants per pool.** One image for all eleven pools; a tool a single pool needs goes
  into this image, not into a sidecar that copies it back out.
