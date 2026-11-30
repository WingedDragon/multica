#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
SOURCE_REPO="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
trap 'rm -rf "$TMP"' EXIT

FAKE_BIN="$TMP/bin"
REPO="$TMP/repo"
HOME_DIR="$TMP/home"
LOG="$TMP/commands.log"

mkdir -p "$FAKE_BIN" "$REPO/server/bin" "$HOME_DIR/.multica"
printf '{}\n' >"$HOME_DIR/.multica/desktop.json"
: >"$LOG"
mkdir -p "$REPO/.agents/skills/multica-selfhost-release/scripts"
cat >"$REPO/.agents/skills/multica-selfhost-release/scripts/build_images.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "build_images $*" >>"$MULTICA_TEST_LOG"
test "$#" -eq 2
test "$1" = "abc1234deadbeef"
printf 'test image archive\n' >"$2"
SH
chmod 0755 "$REPO/.agents/skills/multica-selfhost-release/scripts/build_images.sh"

cat >"$FAKE_BIN/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "git $*" >>"$MULTICA_TEST_LOG"
case "$*" in
  "diff --quiet"|"diff --cached --quiet") ;;
  "rev-parse --abbrev-ref HEAD") echo "feature/selfhost-cli-update" ;;
  "status --porcelain") ;;
  "status --porcelain -- apps/web/next-env.d.ts") ;;
  "restore apps/web/next-env.d.ts") ;;
  "fetch upstream main --tags") ;;
  "ls-remote --exit-code --heads origin feature/selfhost-cli-update")
    if [ -n "${MULTICA_TEST_LS_REMOTE_EXIT:-}" ]; then
      exit "$MULTICA_TEST_LS_REMOTE_EXIT"
    fi
    if [ "${MULTICA_TEST_REMOTE_PUBLISHED:-1}" = "1" ]; then
      exit 0
    fi
    exit 2
    ;;
  "fetch origin feature/selfhost-cli-update") ;;
  "rev-list --count HEAD..origin/feature/selfhost-cli-update")
    echo "${MULTICA_TEST_REMOTE_AHEAD:-0}"
    ;;
  "merge-base --is-ancestor upstream/main HEAD")
    [ "${MULTICA_TEST_UPSTREAM_INTEGRATED:-0}" = "1" ]
    ;;
  "merge --no-ff upstream/main -m chore: merge upstream/main") ;;
  "rebase upstream/main") ;;
  "push --force-with-lease origin feature/selfhost-cli-update") ;;
  "push origin feature/selfhost-cli-update") ;;
  "describe --tags --always --dirty") echo "v0.0.0-test" ;;
  "rev-parse HEAD") echo "abc1234deadbeef" ;;
  "rev-parse --short HEAD") echo "abc1234" ;;
  "fetch wingeddragon feature/selfhost-cli-update") ;;
  "merge --ff-only wingeddragon/feature/selfhost-cli-update") ;;
  *) echo "unexpected git $*" >&2; exit 9 ;;
esac
SH

cat >"$FAKE_BIN/go" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "go $*" >>"$MULTICA_TEST_LOG"
out=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "-o" ]; then
    out="$arg"
    break
  fi
  prev="$arg"
done
if [ -z "$out" ]; then
  echo "go build missing -o" >&2
  exit 9
fi
mkdir -p "$(dirname "$out")"
cat >"$out" <<'BIN'
#!/usr/bin/env bash
echo "multica v0.0.0-test (commit: abc1234, built: test)"
BIN
chmod 0755 "$out"
SH


cat >"$FAKE_BIN/brew" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "brew $*" >>"$MULTICA_TEST_LOG"
case "$*" in
  "list --formula multica") exit 0 ;;
  "uninstall multica") exit 0 ;;
  *) exit 9 ;;
esac
SH

cat >"$FAKE_BIN/install" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "install $*" >>"$MULTICA_TEST_LOG"
/usr/bin/install "$@"
SH

cat >"$FAKE_BIN/scp" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "scp $*" >>"$MULTICA_TEST_LOG"
if [ "${MULTICA_TEST_EXEC_SSH:-0}" = "1" ]; then
  source=""
  destination=""
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "-o" ]; then shift 2; continue; fi
    source="$1"
    destination="$2"
    break
  done
  case "$destination" in
    "${MULTICA_REMOTE_HOST:-dj}:/tmp/multica-images-"*.tar)
      cp "$source" "${destination#*:}"
      ;;
  esac
fi
SH
cat >"$FAKE_BIN/ssh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "ssh $*" >>"$MULTICA_TEST_LOG"
if [ "${MULTICA_TEST_EXEC_SSH:-0}" != "1" ]; then
  cat >>"$MULTICA_TEST_LOG"
  exit 0
fi
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then shift 2; continue; fi
  shift
  break
done
remote_command="${1:-}"
if [ -z "$remote_command" ]; then
  echo "ssh fake received no remote command" >&2
  exit 9
fi
/bin/bash -c "$remote_command"
SH
cat >"$FAKE_BIN/sudo" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "sudo $*" >>"$MULTICA_TEST_LOG"
"$@"
SH

cat >"$FAKE_BIN/systemctl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "systemctl $*" >>"$MULTICA_TEST_LOG"
case "$*" in
  "enable --now docker.service") ;;
  "disable --now multica-backend.service multica-frontend.service") ;;
  "is-active --quiet multica-backend.service"|"is-active --quiet multica-frontend.service"|"is-enabled --quiet multica-backend.service"|"is-enabled --quiet multica-frontend.service") exit 1 ;;
  *) echo "unexpected systemctl $*" >&2; exit 9 ;;
esac
SH

cat >"$FAKE_BIN/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "docker $*" >>"$MULTICA_TEST_LOG"
head="$MULTICA_TEST_HEAD"
remote="$MULTICA_TEST_REMOTE_DIR"
case "$*" in
  compose*)
    test "${MULTICA_RELEASE_HEAD:-}" = "$head"
    test -n "${MULTICA_CONTAINER_UID:-}"
    test -n "${MULTICA_CONTAINER_GID:-}"
    ;;
esac
case "$*" in
  "info") ;;
  "load --input /tmp/multica-images-"*.tar)
    archive="${@:3:1}"
    test -s "$archive"
    ;;
  "image inspect --format {{.Architecture}} multica-selfhost-backend:$head"|"image inspect --format {{.Architecture}} multica-selfhost-web:$head") echo amd64 ;;
  *org.opencontainers.image.revision*) echo "$head" ;;
  "run --rm --network host --entrypoint ./multica multica-selfhost-backend:$head version") echo "multica test (commit: $head, built: test)" ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml up -d --force-recreate backend") ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml up -d --force-recreate frontend") ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml ps -q backend") echo backend-container ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml ps -q frontend") echo frontend-container ;;
  "inspect --format {{.State.Status}} backend-container") echo running ;;
  "inspect --format {{.State.Status}} frontend-container") echo running ;;
  "inspect --format {{.Config.Image}}|{{.State.Status}} backend-container") echo "multica-selfhost-backend:$head|running" ;;
  "inspect --format {{.Config.Image}}|{{.State.Status}} frontend-container") echo "multica-selfhost-web:$head|running" ;;
  *) echo "unexpected docker $*" >&2; exit 9 ;;
esac
SH

cat >"$FAKE_BIN/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "curl $*" >>"$MULTICA_TEST_LOG"
args="$*"
body=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) body="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [[ "$args" == *"/readyz"* ]]; then
  if [[ "$args" != *"--fail"* ]]; then
    echo "readyz request must fail on non-2xx status" >&2
    exit 9
  fi
  echo "readyz=200" >>"$MULTICA_TEST_LOG"
  exit 0
fi
if [[ "$args" == *"--data {}"* ]]; then
  printf '{"error":"email is required"}\n' >"$body"
  printf '400'
fi
SH




cat >"$FAKE_BIN/ditto" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "ditto $*" >>"$MULTICA_TEST_LOG"
SH
chmod 0755 "$FAKE_BIN"/*

PATH="$FAKE_BIN:$PATH" \
HOME="$HOME_DIR" \
MULTICA_REPO="$REPO" \
MULTICA_TEST_LOG="$LOG" \
MULTICA_UPSTREAM_SYNC_STRATEGY=rebase \
MULTICA_TEST_REMOTE_PUBLISHED=1 \
MULTICA_SKIP_DEPLOY=1 \
MULTICA_SKIP_PACKAGE=1 \
MULTICA_SKIP_INSTALL=1 \
"$SCRIPT_DIR/run_release.sh" >/dev/null

grep -Fq 'git fetch upstream main --tags' "$LOG"
grep -Fq 'git rebase upstream/main' "$LOG"
grep -Fq 'git push --force-with-lease origin feature/selfhost-cli-update' "$LOG"
grep -q 'go build .* ./cmd/multica' "$LOG"
test "$(grep -Fc 'brew list --formula multica' "$LOG")" -eq 2
test "$(grep -Fc 'brew uninstall multica' "$LOG")" -eq 2
grep -q "install -m 0755 $REPO/server/bin/multica $HOME_DIR/.local/bin/multica" "$LOG"
grep -Fq 'ssh -o RequestTTY=no my-mbp zsh -lc' "$LOG"
grep -Fq "scp -o RequestTTY=no $REPO/server/bin/multica my-mbp:~/.local/bin/multica.upload." "$LOG"
grep -q 'mv.*multica.upload.*multica.*version' "$LOG"
grep -q 'codesign.*--force.*--sign.*multica.upload' "$LOG"
grep -q 'codesign.*--verify.*--strict.*multica' "$LOG"

test -x "$HOME_DIR/.local/bin/multica"

mkdir -p "$REPO/apps/desktop/dist/mac-arm64/Multica.app"
install_log="$TMP/desktop-install.log"
: >"$install_log"
PATH="$FAKE_BIN:$PATH" \
HOME="$HOME_DIR" \
MULTICA_REPO="$REPO" \
MULTICA_TEST_LOG="$install_log" \
MULTICA_TEST_UPSTREAM_INTEGRATED=1 \
MULTICA_SKIP_CLI_INSTALL=1 \
MULTICA_SKIP_DEPLOY=1 \
MULTICA_SKIP_PACKAGE=1 \
"$SCRIPT_DIR/run_release.sh" >/dev/null
grep -Fq 'ditto -c -k --sequesterRsrc --keepParent' "$install_log"
grep -Fq 'my-mbp:/tmp/multica-app-abc1234.zip' "$install_log"
grep -Fq 'ssh -o RequestTTY=no my-mbp zsh -lc' "$install_log"

run_git_only_case() {
  local name="$1"
  local strategy="$2"
  local remote_published="$3"
  local upstream_integrated="$4"
  local remote_ahead="${5:-0}"
  local case_log="$TMP/$name.log"

  : >"$case_log"
  PATH="$FAKE_BIN:$PATH" \
  HOME="$HOME_DIR" \
  MULTICA_REPO="$REPO" \
  MULTICA_TEST_LOG="$case_log" \
  MULTICA_UPSTREAM_SYNC_STRATEGY="$strategy" \
  MULTICA_TEST_REMOTE_PUBLISHED="$remote_published" \
  MULTICA_TEST_UPSTREAM_INTEGRATED="$upstream_integrated" \
  MULTICA_TEST_REMOTE_AHEAD="$remote_ahead" \
  MULTICA_SKIP_CLI_INSTALL=1 \
  MULTICA_SKIP_DEPLOY=1 \
  MULTICA_SKIP_PACKAGE=1 \
  MULTICA_SKIP_INSTALL=1 \
  "$SCRIPT_DIR/run_release.sh" >/dev/null

  echo "$case_log"
}

auto_published_log="$(run_git_only_case auto-published auto 1 0)"
grep -Fq 'git merge --no-ff upstream/main -m chore: merge upstream/main' "$auto_published_log"
grep -Fq 'git push origin feature/selfhost-cli-update' "$auto_published_log"
! grep -Fq 'git rebase upstream/main' "$auto_published_log"
! grep -Fq 'git push --force-with-lease' "$auto_published_log"

auto_unpublished_log="$(run_git_only_case auto-unpublished auto 0 0)"
grep -Fq 'git rebase upstream/main' "$auto_unpublished_log"
grep -Fq 'git push origin feature/selfhost-cli-update' "$auto_unpublished_log"
! grep -Fq 'git merge --no-ff' "$auto_unpublished_log"
! grep -Fq 'git push --force-with-lease' "$auto_unpublished_log"

already_integrated_log="$(run_git_only_case already-integrated auto 1 1)"
grep -Fq 'git push origin feature/selfhost-cli-update' "$already_integrated_log"
! grep -Fq 'git merge --no-ff' "$already_integrated_log"
! grep -Fq 'git rebase upstream/main' "$already_integrated_log"

invalid_log="$TMP/invalid.log"
: >"$invalid_log"
if PATH="$FAKE_BIN:$PATH" \
  HOME="$HOME_DIR" \
  MULTICA_REPO="$REPO" \
  MULTICA_TEST_LOG="$invalid_log" \
  MULTICA_UPSTREAM_SYNC_STRATEGY=invalid \
  MULTICA_SKIP_CLI_INSTALL=1 \
  MULTICA_SKIP_DEPLOY=1 \
  MULTICA_SKIP_PACKAGE=1 \
  MULTICA_SKIP_INSTALL=1 \
  "$SCRIPT_DIR/run_release.sh" >/dev/null 2>&1; then
  echo "invalid sync strategy should fail" >&2
  exit 1
fi

remote_ahead_log="$TMP/remote-ahead.log"
: >"$remote_ahead_log"
if PATH="$FAKE_BIN:$PATH" \
  HOME="$HOME_DIR" \
  MULTICA_REPO="$REPO" \
  MULTICA_TEST_LOG="$remote_ahead_log" \
  MULTICA_UPSTREAM_SYNC_STRATEGY=auto \
  MULTICA_TEST_REMOTE_PUBLISHED=1 \
  MULTICA_TEST_REMOTE_AHEAD=1 \
  MULTICA_SKIP_CLI_INSTALL=1 \
  MULTICA_SKIP_DEPLOY=1 \
  MULTICA_SKIP_PACKAGE=1 \
  MULTICA_SKIP_INSTALL=1 \
  "$SCRIPT_DIR/run_release.sh" >/dev/null 2>&1; then
  echo "remote-ahead branch should fail before synchronization" >&2
  exit 1
fi

! grep -Fq 'git merge --no-ff' "$remote_ahead_log"
! grep -Fq 'git rebase upstream/main' "$remote_ahead_log"
! grep -Fq 'git push ' "$remote_ahead_log"

remote_lookup_error_log="$TMP/remote-lookup-error.log"
: >"$remote_lookup_error_log"
if PATH="$FAKE_BIN:$PATH" \
  HOME="$HOME_DIR" \
  MULTICA_REPO="$REPO" \
  MULTICA_TEST_LOG="$remote_lookup_error_log" \
  MULTICA_UPSTREAM_SYNC_STRATEGY=auto \
  MULTICA_TEST_LS_REMOTE_EXIT=128 \
  MULTICA_SKIP_CLI_INSTALL=1 \
  MULTICA_SKIP_DEPLOY=1 \
  MULTICA_SKIP_PACKAGE=1 \
  MULTICA_SKIP_INSTALL=1 \
  "$SCRIPT_DIR/run_release.sh" >/dev/null 2>&1; then
  echo "remote lookup failure should abort instead of selecting rebase" >&2
  exit 1
fi

! grep -Fq 'git merge --no-ff' "$remote_lookup_error_log"
! grep -Fq 'git rebase upstream/main' "$remote_lookup_error_log"
! grep -Fq 'git push ' "$remote_lookup_error_log"


remote_root="$TMP/dj"
mkdir -p "$remote_root/.gitlab-vcs-cutover-abc1234-1"
printf 'user-owned recovery metadata\n' >"$remote_root/.gitlab-vcs-cutover.state"
printf 'user-owned snapshot\n' >"$remote_root/.gitlab-vcs-cutover-abc1234-1/database.dump"
mkdir -p "$remote_root/data/uploads" "$remote_root/tmp"
printf 'existing user upload\n' >"$remote_root/data/uploads/existing.txt"
printf 'REMOTE_API_URL=http://127.0.0.1:8080\nPORT=8080\nFRONTEND_PORT=3000\n' >"$remote_root/.env"
cp "$SOURCE_REPO/docker-compose.selfhost.release.yml" "$remote_root/"
integration_log="$TMP/container-deploy.log"
: >"$integration_log"
PATH="$FAKE_BIN:$PATH" \
HOME="$HOME_DIR" \
MULTICA_REPO="$REPO" \
MULTICA_REMOTE_DIR="$remote_root" \
MULTICA_TEST_REMOTE_DIR="$remote_root" \
MULTICA_TEST_HEAD=abc1234deadbeef \
MULTICA_TEST_LOG="$integration_log" \
MULTICA_TEST_EXEC_SSH=1 \
MULTICA_UPSTREAM_SYNC_STRATEGY=auto \
MULTICA_TEST_UPSTREAM_INTEGRATED=1 \
MULTICA_SKIP_CLI_INSTALL=1 \
MULTICA_SKIP_PACKAGE=1 \
MULTICA_SKIP_INSTALL=1 \
"$SCRIPT_DIR/run_release.sh" >/dev/null
grep -Fq 'build_images abc1234deadbeef' "$integration_log"
grep -Fq 'docker load --input /tmp/multica-images-' "$integration_log"
grep -Fq 'docker image inspect --format {{.Architecture}} multica-selfhost-backend:abc1234deadbeef' "$integration_log"
grep -Fq 'docker image inspect --format {{.Architecture}} multica-selfhost-web:abc1234deadbeef' "$integration_log"
grep -Fq 'docker image inspect --format {{index .Config.Labels "org.opencontainers.image.revision"}} multica-selfhost-backend:abc1234deadbeef' "$integration_log"
grep -Fq 'docker image inspect --format {{index .Config.Labels "org.opencontainers.image.revision"}} multica-selfhost-web:abc1234deadbeef' "$integration_log"
grep -Fq 'docker run --rm --network host --entrypoint ./multica' "$integration_log"
grep -Fq 'docker compose --env-file' "$integration_log"
grep -Fq 'systemctl disable --now multica-backend.service multica-frontend.service' "$integration_log"
grep -Fq 'curl --noproxy * --max-time 5' "$integration_log"
grep -Fq 'http://127.0.0.1:3000/' "$integration_log"
grep -Fq 'https://multica.zxyh.club/auth/send-code' "$integration_log"
grep -Fq 'http://127.0.0.1:8080/readyz' "$integration_log"
grep -Fq 'readyz=200' "$integration_log"
test "$(grep -Fc "docker compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate backend" "$integration_log")" -eq 1
test "$(grep -Fc "docker compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate frontend" "$integration_log")" -eq 1
disable_line="$(grep -n '^systemctl disable --now multica-backend.service multica-frontend.service' "$integration_log" | cut -d: -f1)"
backend_line="$(grep -n 'docker compose .* up -d --force-recreate backend' "$integration_log" | cut -d: -f1)"
frontend_line="$(grep -n 'docker compose .* up -d --force-recreate frontend' "$integration_log" | cut -d: -f1)"
test "$disable_line" -lt "$backend_line"
test "$backend_line" -lt "$frontend_line"
load_line="$(grep -n 'docker load --input /tmp/multica-images-' "$integration_log" | cut -d: -f1)"
version_line="$(grep -n 'docker run --rm --network host --entrypoint ./multica' "$integration_log" | cut -d: -f1)"
backend_probe_line="$(grep -Fn 'curl --noproxy * --max-time 5' "$integration_log" | cut -d: -f1)"
readyz_line="$(grep -n 'http://127.0.0.1:8080/readyz' "$integration_log" | cut -d: -f1)"
test "$load_line" -lt "$disable_line"
test "$version_line" -lt "$disable_line"
test "$backend_line" -lt "$backend_probe_line"
test "$backend_probe_line" -lt "$frontend_line"
test "$backend_probe_line" -lt "$readyz_line"
test "$readyz_line" -lt "$frontend_line"
test "$(cat "$remote_root/.gitlab-vcs-cutover.state")" = "user-owned recovery metadata"
test "$(cat "$remote_root/.gitlab-vcs-cutover-abc1234-1/database.dump")" = "user-owned snapshot"
test "$(cat "$remote_root/data/uploads/existing.txt")" = "existing user upload"
grep -Fxq 'REMOTE_API_URL=http://127.0.0.1:8080' "$remote_root/.env"
! grep -Fq 'MULTICA_RELEASE_HEAD=' "$remote_root/.env"