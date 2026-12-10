# agent-swarm-images

The worker image this cluster's [agent-swarm](https://github.com/desplega-ai/agent-swarm)
pools run. One product: `ghcr.io/2017fighting/agent-swarm-worker`.

The decision this repository implements — why a derived image instead of an injection
sidecar, why these six tools, why `direnv` is installed but not hooked, why kubectl moved
here — is **ADR-0069 in [`2017fighting/home-ops`](https://github.com/2017fighting/home-ops)**
(`docs/adr/0069-pools-run-a-toolbox-image.md`). That ADR is the "why"; this file is the
operating manual.

## What it is

    ghcr.io/desplega-ai/agent-swarm-worker:<upstream tag>     ← upstream worker-full (Renovate-tracked FROM)
      + mise, uv + uvx, direnv, fd, rg, yq                    ← static release binaries, ARG + SHA-256
      + kubectl                                               ← COPY --from docker.io/alpine/k8s:<cluster minor>

`worker-full`, not `:slim`: the Playwright Chromium build, `agent-browser`, the build
toolchain, glab and the postgres/redis servers are what the ux and coder pools use.

## The two version signals

| what moved | who notices | what you do |
| --- | --- | --- |
| an upstream `agent-swarm-worker` release | Renovate here (the `FROM` line) | merge the PR → this workflow publishes `v<new base>-r<N>` → bump `workerImage.tag` in home-ops |
| a tool release | Renovate here (the `# renovate:` ARGs) | merge → **paste the new SHA-256 into the `ARG <NAME>_SHA256` line** (Renovate does not compute it, and the build fails on `sha256sum -c` until you do) → publish → bump home-ops |
| the cluster's k8s minor | nobody — it is a manual pin | bump `docker.io/alpine/k8s:<tag>` here in the same commit as `k8s_version` in home-ops' `terraform/variables.tf`, then publish |

A tool version PR arrives with a stale checksum by design: a wrong-version binary must
never reach a pool, and "the build refused" is the cheapest way to say so.

## Publishing

Push to `main` (or `workflow_dispatch`) → `.github/workflows/publish.yml` reads the base tag
out of the Dockerfile, sets `v<base>-r<run number>`, refuses to overwrite an existing tag,
and pushes `linux/amd64` only (all three nodes are Talos `metal-amd64`).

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
