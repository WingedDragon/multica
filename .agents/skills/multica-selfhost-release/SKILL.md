---
name: multica-selfhost-release
description: Use for self-hosted Multica releases, upstream synchronization, dj deployment, desktop packaging, Loop sync, and personal Android builds from my-mini.
---

# Multica Selfhost Release

Use this skill for the recurring self-hosted Multica release path:

1. Commit only task-related changes on the current branch.
2. Inspect the branch lifecycle and published state, then choose merge, rebase, or no-op for `upstream/main`.
3. Push normally after merge/no-op; use `--force-with-lease` only when rebasing an already-published branch.
4. Build and install the CLI on my-mini and my-mbp.
5. Build pinned Linux/amd64 images on my-mini, publish them through my-mbp to the Tencent registry, then pull and deploy them on dj with Docker Compose.
6. Run `./scripts/package.sh` on my-mini and install the desktop app on my-mbp.
7. Verify the pinned commit, both CLIs, desktop app, containers, and HTTP endpoints.

## Choose Merge or Rebase

Do not mechanically rebase every release. Decide from the actual branch state and the cost of the next upstream update.

| Dimension | Rebase | Merge |
| --- | --- | --- |
| History | Rewrites the branch's unique commits onto the new base | Preserves published ancestry and adds one merge commit |
| Push | Published branches require `--force-with-lease` | Normal push |
| Deployed/shared checkout | May stop fast-forwarding and require a verified reset | Usually continues to fast-forward |
| Conflict handling | Replays commits one by one; the same logical conflict may recur | Resolves the upstream integration once per merge |
| Best fit | Short-lived, private branch with few commits; clean history before an upstream PR | Long-lived self-host branch that is published, deployed, shared, or repeatedly updated from upstream |

Use this decision order:

1. If `upstream/main` is already an ancestor of `HEAD`, do not create a merge commit or rebase; push normally.
2. If `origin/<branch>` contains commits absent locally, stop and integrate those commits first. Never overwrite them during release.
3. Choose **merge** when the branch is long-lived, already published/deployed, has substantial independent history, is used by another checkout, or will keep receiving upstream updates.
4. Choose **rebase** only when the branch is private or disposable, has no downstream consumer, and rewriting its commits is intentional.
5. If evidence is mixed, prefer merge because it preserves history and makes later recurring upstream integrations easier.

The script's `auto` mode uses published state as a conservative mechanical proxy: published branch -> merge; unpublished branch -> rebase. For a known long-lived branch, explicitly set `MULTICA_UPSTREAM_SYNC_STRATEGY=merge` rather than relying only on the proxy.

Run releases from `my-mini:/data/workspace/multica`. `my-mbp` receives the CLI and desktop app and runs the Docker CLI for registry publication; `dj` hosts the Compose-managed backend and frontend. The release reuses dj's existing database, `.env`, upload directory, and reverse-proxy ports. Loop sync runs independently on my-mini.
Use a login shell on my-mini so `/opt/homebrew/bin/bash` (Bash 5), Go, Node, pnpm, Docker, and `file` are on `PATH`. The image build requires a clean checkout at the pinned full SHA, native Apple Silicon (`Darwin/arm64`), Docker Buildx, and an available local Docker daemon. The macOS system Bash 3 cannot parse the release script.

## Loop Sync on my-mini

`apps/loop-sync` runs as the user-level Super service `multica-loop-sync`, independently of the `dj` backend and web release. Deploy only when Loop sync is in scope; it does not require the full Multica release workflow.

- Code: `my-mini:~/apps/loop-sync/`.
- Configuration: `my-mini:~/.config/loop-sync/config.json`; each binding has a Loop credential environment-variable name, both workspace IDs, member mappings and its own state file. See `apps/loop-sync/README.md`.
- Credentials: `my-mini:~/.config/loop-sync/tokens.env`, mode 600. Super sources this file without printing its values. Keep credentials and state off the repository; never replace existing config, tokens or state during code deployment.
- State: one file per binding under `~/.config/loop-sync/state/`; retain it across deployments. Confirm the intended mappings before enabling a binding: the first scan imports all matching open Loop tasks.
- Super declaration: `~/.super/conf/conf.d/loop-sync.toml`, `prune = false`, `autostart = true`, command `/Users/dong/.local/bin/node /Users/dong/apps/loop-sync/main.mjs /Users/dong/.config/loop-sync/config.json`.

Run the focused tests and update the service without syncing configuration or state:

```bash
node --test apps/loop-sync/*.test.mjs
rsync -az apps/loop-sync/ "$HOME/apps/loop-sync/"
export PATH="$HOME/.local/bin:$PATH" SUPER_ROOT="$HOME/.super"
super restart multica-loop-sync --wait-healthy --timeout 30
super info multica-loop-sync
super logs multica-loop-sync --tail 50
```

If the service is not registered, create the user-level Super declaration with the paths above and apply it with `super apply --file ~/.super/conf/conf.d/loop-sync.toml`. An empty `bindings` array keeps the service running but does not synchronize anything. After editing configuration or credentials, restart the service; check logs and verify actual task synchronization separately from Super's process health.

## Important Judgement

- Treat `package.json` `pnpm.onlyBuiltDependencies` additions as valuable when `pnpm install` or packaging needs native/postinstall dependencies such as `sharp`, `electron-winstaller`, `protobufjs`, `msw`, `core-js`, `unicode-animations`, or `unrs-resolver`.
- Do not use `git add .`. Stage only the files that belong to the requested release.
- If the remote working tree has a valuable change, copy it back locally, commit it on the current branch, apply the chosen upstream synchronization strategy, push, then update the remote checkout.
- If the remote working tree has only generated noise, leave it uncommitted or restore it only when it blocks a Git operation.
- If a rebase intentionally rewrites published history, the deployment checkout may no longer fast-forward. The script must stop rather than reset automatically; inspect the remote commits and only perform a manual reset after separately confirming the rewrite and target SHA.
- Never use a force push after merge. Never use plain `--force`; a published rebase requires `--force-with-lease`.
- Pin one final `HEAD` after synchronization. Build the CLI, both container images, package the desktop app, and verify every artifact against that commit. If conflict repair or any other fix creates a later commit, restart the full workflow from CLI build; never mix artifacts from different commits.
- On `my-mbp`, ad-hoc sign the uploaded CLI before replacing `~/.local/bin/multica`, then verify its signature and version.

## Native OMP Merge Policy (2026-08-11)

The native OMP merge was integrated in `4b009c11b8c4b707e4d7e2cd898e53a3b2d09255`. Treat this as a behavioral boundary, not a provider-label rename:

- The OMP descriptor may share only runtime metadata and the minimal JSONL event decoder with Pi. OMP remains an independent runtime identity, profile, discovery path, and display name.
- Invoke OMP as `omp -p --mode json --session-dir <dir> [--resume <id>] [--model <provider/model>] [--thinking <level>] <prompt>`. Do not replace it with Pi's `--session <file>` protocol or split the complete selector into Pi's provider/model flags.
- Discover with `omp models --no-extensions --json` and a 15-second timeout. Retain `MULTICA_OMP_MODEL` as the full-selector manual fallback when discovery fails.
- Classify explicit missing-session failures from bounded stderr as resume rejection; only then retry once from a guarded fresh session.
- Catalog data governs per-model thinking compatibility. Do not hard-code Pi's or a provider-wide OMP effort allowlist.
- Keep workspace-injected Skills in `.omp/skills/<slug>/SKILL.md` and OMP user Skills in `.omp/agent/skills`; never write OMP Skills under `.pi`.
- Use uppercase `OMP` in runtime labels, documentation, UI aliases, and transcript rendering.

When resolving future `upstream/main` conflicts, retain these native semantics even if upstream changes the Pi-compatible adapter. A post-merge repair creates a new final HEAD, so rebuild every release artifact from that commit.

## Container Image Deployment

`build_images.sh <full-commit-sha>` accepts exactly one complete lowercase SHA-1 or SHA-256 and builds on native Apple Silicon my-mini. It runs the web typecheck/build, cross-compiles the backend binaries, and uses `docker buildx build --platform linux/amd64 --load` to leave `multica-selfhost-backend:<full-sha>` and `multica-selfhost-web:<full-sha>` in my-mini's local Docker daemon. It verifies both platforms and OCI revision labels against the SHA. Preconditions are a clean worktree whose `HEAD` exactly matches that SHA, Bash 5, pnpm/Node, Go, Docker Buildx, a running Docker daemon, and `file`.

BuildKit's cache remains on my-mini for local reuse. The builder creates temporary allowlisted Docker contexts and removes them on exit; it excludes checkout caches, host `node_modules`, `.env`, and credential files from those contexts. Images remain available in the local daemon for the publish step. No `docker save` archive is created or transferred.

The publish step requires SSH from my-mini to my-mbp and the `my-mini` SSH alias from my-mbp back to my-mini. On my-mbp, the release uses the existing Docker CLI and Tencent registry login stored in its Docker credential store. With `DOCKER_HOST=ssh://my-mini`, tag and push requests operate on my-mini's daemon while the CLI obtains registry credentials on my-mbp; my-mini does not need a registry login. A temporary `ssh` wrapper is prepended to `PATH` after `/opt/homebrew/bin:/usr/local/bin`; it rewrites Docker's single remote-command argument `docker system dial-stdio` to `/usr/local/bin/docker system dial-stdio`, then invokes `/usr/bin/ssh`. The wrapper is removed on exit. Credentials are not passed as command arguments or persisted by the release.

The images are tagged and pushed as `jpccr.ccs.tencentyun.com/agent-team/multica-backend:<full-sha>` and `jpccr.ccs.tencentyun.com/agent-team/multica-web:<full-sha>`. dj must be able to pull those refs using its existing Docker credentials. Before stopping either application systemd service, the release pulls each image and verifies its `amd64` architecture, full OCI revision label, and exact registry tag; it also verifies the backend binary reports the pinned commit. Compose uses the registry refs and `MULTICA_RELEASE_HEAD=<full SHA>`.

The release-only Compose file is `docker-compose.selfhost.release.yml`. It uses host networking so the backend can reach dj's existing PostgreSQL on `127.0.0.1:5432` and the frontend can use the existing `REMOTE_API_URL=http://127.0.0.1:8080`. The containers use the existing `~/apps/multica/.env`, backend/frontend ports `8080`/`3000`, and `~/apps/multica/data/uploads` mounted at `/app/data/uploads`. The backend runs as the SSH user's numeric UID/GID to preserve host upload ownership; the web container keeps its image-defined non-root user.

Only after both pulled images pass validation does the release stop and disable `multica-backend.service` and `multica-frontend.service`, enable Docker, and start the backend and frontend with `restart: unless-stopped`. The backend image entrypoint runs the normal schema migration once before serving. A failed migration or health check fails the release and leaves the old systemd services disabled; there is no database backup or automatic rollback. Previous commit-tagged registry images are not pruned.

Verify both image architectures, OCI revision labels and exact tags, the backend binary's reported full commit, the running containers' exact registry image refs, backend `/readyz` schema readiness and email-validation response, the local frontend endpoint, and the public frontend/API path. Host networking and the bind-mounted uploads keep the existing database, reverse proxy, and files in place.

## Standard Workflow

Before running the full workflow:

```bash
cd /data/workspace/multica
git status --short --branch
git log --oneline --decorate -5
```

If there are uncommitted task changes, run targeted tests, stage only those files, then commit. Inspect both upstream and origin before choosing a strategy:

```bash
branch="$(git rev-parse --abbrev-ref HEAD)"
git fetch upstream main --tags
git rev-list --left-right --count "upstream/main...HEAD"
git merge-base --is-ancestor upstream/main HEAD && echo "upstream already integrated"
if git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
  git fetch origin "$branch"
  git rev-list --left-right --count "HEAD...origin/$branch"
else
  remote_status=$?
  if [ "$remote_status" -ne 2 ]; then
    echo "Cannot determine origin branch state (exit $remote_status); abort." >&2
    exit 1
  fi
fi
```

For a long-lived or published self-host branch, merge and push normally:

```bash
git merge --no-ff upstream/main -m "chore: merge upstream/main"
git push origin "$branch"
```

For a private short-lived branch, rebase. Force-with-lease is only for an intentionally rewritten published branch:

```bash
git rebase upstream/main
git push origin "$branch"                         # unpublished branch
git push --force-with-lease origin "$branch"      # published branch, rewrite explicitly intended
```

Build the CLI on my-mini and install it locally and on my-mbp using `run_release.sh`. The script signs the uploaded CLI and verifies the commit on both hosts.

`run_release.sh` fast-forwards the dj checkout and verifies it matches the pinned `HEAD`, builds the images directly into my-mini's Docker daemon, then uses my-mbp's Docker CLI over `ssh://my-mini` to tag and push both full-SHA registry refs. It does not save, scp, or load an image archive. The remote script pulls and validates both registry images before stopping the former systemd services, then deploys with `docker-compose.selfhost.release.yml` and the ephemeral `MULTICA_RELEASE_HEAD=<full SHA>` Compose variable. The SHA is not written to `.env` or another persistent configuration file.

The release Compose file reuses dj's existing `.env`, local PostgreSQL, `8080`/`3000` ports, reverse proxy, and `data/uploads` directory. Both containers use host networking so PostgreSQL's loopback listener and the frontend's `REMOTE_API_URL=http://127.0.0.1:8080` remain reachable. The backend runs with the remote user's UID/GID so new uploads remain writable by that user.

Before stopping the former systemd application services, the release pulls and verifies both full-SHA registry images. It then enables Docker at boot, starts Compose containers with `restart: unless-stopped`, and waits for backend HTTP validation before starting the frontend. The backend entrypoint runs its normal schema migration. No database or application backup is made, no GitLab cutover is run, and failures are reported without automatic database restore or rollback. Do not report a release complete unless the pinned remote commit, image identities, both containers, and direct/public HTTP checks all match.

Package on my-mini and install the app on my-mbp with `run_release.sh`. The target must have `~/.multica/desktop.json`; its runtime configuration is not embedded in the app.

Verify both CLI commits, the desktop app version, the remote checkout SHA and service health against the pinned final `HEAD`. A mismatch means the release is incomplete.

## Scripted Path

For the routine case where the local worktree is already clean and all changes are committed, run:

```bash
/data/workspace/multica/.agents/skills/multica-selfhost-release/scripts/run_release.sh
```

Useful environment overrides:

MULTICA_REPO=/data/workspace/multica
MULTICA_UPSTREAM_SYNC_STRATEGY=auto  # auto | merge | rebase
MULTICA_UPSTREAM_PIN="<full 40- or 64-character commit SHA>" # optional; freeze reviewed upstream baseline
MULTICA_DESKTOP_HOST=my-mbp       # CLI and desktop app installation host
MULTICA_REMOTE_HOST=dj            # deployment host
MULTICA_REMOTE_DIR=/home/ubuntu/apps/multica
MULTICA_REMOTE_NAME=wingeddragon
MULTICA_SKIP_DEPLOY=1
MULTICA_SKIP_PACKAGE=1
MULTICA_SKIP_INSTALL=1
MULTICA_SKIP_CLI_INSTALL=1
For a release based on a reviewed upstream commit already merged into current `HEAD`, set `MULTICA_UPSTREAM_PIN` to its full 40-character SHA-1 or 64-character SHA-256 commit ID. The script requires it to resolve exactly to a commit and be an ancestor of `HEAD`; pin mode skips `upstream/main` fetch/update and does not merge or rebase. It still checks and fetches `origin/<branch>`, rejects origin-ahead commits, and pushes normally. It then pins the unchanged final `HEAD` for build artifacts and deployment. The pin does not claim to include later upstream changes. Omit it to retain the default fetch/merge/rebase behavior.

The script intentionally exits on a dirty local worktree, an invalid strategy, an indeterminate origin lookup, an origin branch with commits missing locally, or a non-fast-forward deployment checkout. Commit, integrate, or inspect deliberately first, then rerun it.

## Personal Android APK

For a locally built, self-signed Android release APK that targets the deployed
self-host rather than the public Multica endpoints, read
[`references/android-personal-apk.md`](references/android-personal-apk.md).
This is a client-only workflow; it neither deploys nor changes the self-host.
