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
mkdir -p "$HOME_DIR/.config/multica-registry"
printf '{}\n' >"$HOME_DIR/.config/multica-registry/config.json"
chmod 0600 "$HOME_DIR/.config/multica-registry/config.json"
: >"$LOG"
mkdir -p "$REPO/.agents/skills/multica-selfhost-release/scripts"
cat >"$REPO/.agents/skills/multica-selfhost-release/scripts/build_images.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "build_images $*" >>"$MULTICA_TEST_LOG"
test "$#" -eq 1
test "$1" = "${MULTICA_TEST_HEAD:-abc1234deadbeef}"
mkdir -p "$MULTICA_TEST_REGISTRY_STATE"
: >"$MULTICA_TEST_REGISTRY_STATE/built_backend"
: >"$MULTICA_TEST_REGISTRY_STATE/built_web"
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
  "rev-parse HEAD") echo "${MULTICA_TEST_HEAD:-abc1234deadbeef}" ;;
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
SH
cat >"$FAKE_BIN/ssh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "ssh $*" >>"$MULTICA_TEST_LOG"
host=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    -T|-n|-q) shift ;;
    *) host="$1"; shift; break ;;
  esac
done
if [ "${MULTICA_TEST_EXEC_SSH:-0}" != "1" ]; then
  cat >>"$MULTICA_TEST_LOG"
  exit 0
fi
docker() {
  "$MULTICA_TEST_FAKE_DOCKER" "$@"
}
export -f docker
remote_command="${1:-}"
if [ -z "$remote_command" ]; then
  echo "ssh fake received no remote command" >&2
  exit 9
fi
MULTICA_TEST_SSH_HOST="$host" /bin/bash -c "$remote_command"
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
state="$MULTICA_TEST_REGISTRY_STATE"
case "$*" in
  "enable --now docker.service") ;;
  "disable --now multica-backend.service multica-frontend.service")
    test "$MULTICA_TEST_SSH_HOST" = dj
    for image in backend web; do
      test -f "$state/pulled_$image"
      test -f "$state/architecture_$image"
      test -f "$state/revision_$image"
      test -f "$state/tag_$image"
    done
    ;;
  "is-active --quiet multica-backend.service"|"is-active --quiet multica-frontend.service"|"is-enabled --quiet multica-backend.service"|"is-enabled --quiet multica-frontend.service") exit 1 ;;
  *) echo "unexpected systemctl $*" >&2; exit 9 ;;
esac
SH
cat >"$FAKE_BIN/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
echo "docker[$MULTICA_TEST_SSH_HOST] $*" >>"$MULTICA_TEST_LOG"
head="$MULTICA_TEST_HEAD"
remote="$MULTICA_TEST_REMOTE_DIR"
state="$MULTICA_TEST_REGISTRY_STATE"
registry="jpccr.ccs.tencentyun.com/agent-team"
backend_local="multica-selfhost-backend:$head"
frontend_local="multica-selfhost-web:$head"
backend_image="$registry/multica-backend:$head"
frontend_image="$registry/multica-web:$head"
ensure_mini_registry_config() {
  test "$MULTICA_TEST_SSH_HOST" = my-mini
  test "${DOCKER_CONFIG:-}" = "$HOME/.config/multica-registry"
  test -f "$DOCKER_CONFIG/config.json"
  echo "docker-config[$MULTICA_TEST_SSH_HOST] $DOCKER_CONFIG" >>"$MULTICA_TEST_LOG"
}
compose_image() {
  local service="$1"
  awk -v service="$service" '
    $0 == "  " service ":" { in_service = 1; next }
    in_service && /^  [[:alnum:]_-]+:/ { exit }
    in_service && $1 == "image:" {
      sub(/^[[:space:]]*image:[[:space:]]*/, "")
      print
      exit
    }
  ' "$remote/docker-compose.selfhost.release.yml"
}
case "$*" in
  compose*)
    test "$MULTICA_TEST_SSH_HOST" = dj
    test "${MULTICA_RELEASE_HEAD:-}" = "$head"
    test -n "${MULTICA_CONTAINER_UID:-}"
    test -n "${MULTICA_CONTAINER_GID:-}"
    test -f "$state/tag_backend"
    test -f "$state/tag_web"
    ;;
esac
case "$*" in
  "info") test "$MULTICA_TEST_SSH_HOST" = dj ;;
  "tag $backend_local $backend_image")
    ensure_mini_registry_config
    test -f "$state/built_backend"
    : >"$state/tagged_backend"
    ;;
  "tag $frontend_local $frontend_image")
    ensure_mini_registry_config
    test -f "$state/built_web"
    : >"$state/tagged_web"
    ;;
  "push $backend_image")
    ensure_mini_registry_config
    test -f "$state/tagged_backend"
    : >"$state/published_backend"
    ;;
  "push $frontend_image")
    ensure_mini_registry_config
    test -f "$state/tagged_web"
    : >"$state/published_web"
    ;;
  "pull $backend_image")
    test "$MULTICA_TEST_SSH_HOST" = dj
    test -f "$state/published_backend"
    : >"$state/pulled_backend"
    ;;
  "pull $frontend_image")
    test "$MULTICA_TEST_SSH_HOST" = dj
    test -f "$state/published_web"
    : >"$state/pulled_web"
    ;;
  "image inspect --format {{.Architecture}} $backend_image")
    test -f "$state/pulled_backend"
    : >"$state/architecture_backend"
    echo amd64
    ;;
  "image inspect --format {{.Architecture}} $frontend_image")
    test -f "$state/pulled_web"
    : >"$state/architecture_web"
    echo amd64
    ;;
  "image inspect --format {{index .Config.Labels \"org.opencontainers.image.revision\"}} $backend_image")
    test -f "$state/architecture_backend"
    : >"$state/revision_backend"
    echo "$head"
    ;;
  "image inspect --format {{index .Config.Labels \"org.opencontainers.image.revision\"}} $frontend_image")
    test -f "$state/architecture_web"
    : >"$state/revision_web"
    echo "$head"
    ;;
  "image inspect --format {{json .RepoTags}} $backend_image")
    test -f "$state/revision_backend"
    : >"$state/tag_backend"
    printf '["%s"]\n' "$backend_image"
    ;;
  "image inspect --format {{json .RepoTags}} $frontend_image")
    test -f "$state/revision_web"
    : >"$state/tag_web"
    printf '["%s"]\n' "$frontend_image"
    ;;
  "run --rm --network host --entrypoint ./multica $backend_image version")
    test -f "$state/tag_backend"
    echo "multica test (commit: $head, built: test)"
    ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml up -d --force-recreate backend")
    expected_compose_image="$registry/multica-backend:\${MULTICA_RELEASE_HEAD:?MULTICA_RELEASE_HEAD is required}"
    test "$(compose_image backend)" = "$expected_compose_image"
    : >"$state/compose_backend"
    ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml up -d --force-recreate frontend")
    expected_compose_image="$registry/multica-web:\${MULTICA_RELEASE_HEAD:?MULTICA_RELEASE_HEAD is required}"
    test "$(compose_image frontend)" = "$expected_compose_image"
    : >"$state/compose_web"
    ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml ps -q backend") echo backend-container ;;
  "compose --env-file $remote/.env -f $remote/docker-compose.selfhost.release.yml ps -q frontend") echo frontend-container ;;
  "inspect --format {{.State.Status}} backend-container"|"inspect --format {{.State.Status}} frontend-container") echo running ;;
  "inspect --format {{.Config.Image}}|{{.State.Status}} backend-container")
    test -f "$state/compose_backend"
    echo "$backend_image|running"
    ;;
  "inspect --format {{.Config.Image}}|{{.State.Status}} frontend-container")
    test -f "$state/compose_web"
    echo "$frontend_image|running"
    ;;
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
release_head="0123456789abcdef0123456789abcdef01234567"
registry="jpccr.ccs.tencentyun.com/agent-team"
backend_image="$registry/multica-backend:$release_head"
frontend_image="$registry/multica-web:$release_head"
registry_state="$TMP/registry-state"
mkdir -p "$registry_state"
PATH="$FAKE_BIN:$PATH" \
HOME="$HOME_DIR" \
MULTICA_REPO="$REPO" \
MULTICA_REMOTE_DIR="$remote_root" \
MULTICA_TEST_REMOTE_DIR="$remote_root" \
MULTICA_TEST_HEAD="$release_head" \
MULTICA_TEST_REGISTRY_STATE="$registry_state" \
MULTICA_TEST_FAKE_DOCKER="$FAKE_BIN/docker" \
MULTICA_TEST_LOG="$integration_log" \
MULTICA_TEST_SSH_HOST=my-mini \
MULTICA_TEST_EXEC_SSH=1 \
MULTICA_UPSTREAM_SYNC_STRATEGY=auto \
MULTICA_TEST_UPSTREAM_INTEGRATED=1 \
MULTICA_SKIP_CLI_INSTALL=1 \
MULTICA_SKIP_PACKAGE=1 \
MULTICA_SKIP_INSTALL=1 \
"$SCRIPT_DIR/run_release.sh" >/dev/null
grep -Fxq "build_images $release_head" "$integration_log"
test "$(grep -Fc "docker-config[my-mini] $HOME_DIR/.config/multica-registry" "$integration_log")" -eq 4
! grep -Fq 'docker-transport ' "$integration_log"
! grep -Fq 'scp ' "$integration_log"
! grep -Fq 'multica-images-' "$integration_log"
! grep -Fq 'docker[my-mbp]' "$integration_log"
grep -Fq "docker[my-mini] tag multica-selfhost-backend:$release_head $backend_image" "$integration_log"
grep -Fq "docker[my-mini] push $backend_image" "$integration_log"
grep -Fq "docker[my-mini] tag multica-selfhost-web:$release_head $frontend_image" "$integration_log"
grep -Fq "docker[my-mini] push $frontend_image" "$integration_log"
grep -Fq "docker[dj] pull $backend_image" "$integration_log"
grep -Fq "docker[dj] pull $frontend_image" "$integration_log"
! grep -Fq 'DOCKER_HOST="ssh://my-mini"' "$SCRIPT_DIR/run_release.sh"
! grep -Fq 'multica-docker-ssh.' "$SCRIPT_DIR/run_release.sh"
grep -Fq "docker[dj] image inspect --format {{.Architecture}} $backend_image" "$integration_log"
grep -Fq "docker[dj] image inspect --format {{.Architecture}} $frontend_image" "$integration_log"
grep -Fq "docker[dj] image inspect --format {{index .Config.Labels \"org.opencontainers.image.revision\"}} $backend_image" "$integration_log"
grep -Fq "docker[dj] image inspect --format {{index .Config.Labels \"org.opencontainers.image.revision\"}} $frontend_image" "$integration_log"
grep -Fq "docker[dj] image inspect --format {{json .RepoTags}} $backend_image" "$integration_log"
grep -Fq "docker[dj] image inspect --format {{json .RepoTags}} $frontend_image" "$integration_log"
grep -Fq "docker[dj] run --rm --network host --entrypoint ./multica $backend_image version" "$integration_log"
grep -Fq 'docker[dj] compose --env-file' "$integration_log"
grep -Fq 'systemctl disable --now multica-backend.service multica-frontend.service' "$integration_log"
grep -Fq 'curl --noproxy * --max-time 5' "$integration_log"
grep -Fq 'http://127.0.0.1:3000/' "$integration_log"
grep -Fq 'https://multica.zxyh.club/auth/send-code' "$integration_log"
grep -Fq 'http://127.0.0.1:8080/readyz' "$integration_log"
grep -Fq 'readyz=200' "$integration_log"
test "$(grep -Fc "docker[dj] compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate backend" "$integration_log")" -eq 1
test "$(grep -Fc "docker[dj] compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate frontend" "$integration_log")" -eq 1
disable_line="$(grep -n '^systemctl disable --now multica-backend.service multica-frontend.service' "$integration_log" | cut -d: -f1)"
backend_line="$(grep -n -F "docker[dj] compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate backend" "$integration_log" | cut -d: -f1)"
frontend_line="$(grep -n -F "docker[dj] compose --env-file $remote_root/.env -f $remote_root/docker-compose.selfhost.release.yml up -d --force-recreate frontend" "$integration_log" | cut -d: -f1)"
publish_backend_line="$(grep -n -F "docker[my-mini] push $backend_image" "$integration_log" | cut -d: -f1)"
publish_frontend_line="$(grep -n -F "docker[my-mini] push $frontend_image" "$integration_log" | cut -d: -f1)"
pull_backend_line="$(grep -n -F "docker[dj] pull $backend_image" "$integration_log" | cut -d: -f1)"
pull_frontend_line="$(grep -n -F "docker[dj] pull $frontend_image" "$integration_log" | cut -d: -f1)"
version_line="$(grep -n -F "docker[dj] run --rm --network host --entrypoint ./multica $backend_image version" "$integration_log" | cut -d: -f1)"
backend_probe_line="$(grep -Fn 'curl --noproxy * --max-time 5' "$integration_log" | cut -d: -f1)"
readyz_line="$(grep -n 'http://127.0.0.1:8080/readyz' "$integration_log" | cut -d: -f1)"
test "$publish_backend_line" -lt "$pull_backend_line"
test "$publish_frontend_line" -lt "$pull_frontend_line"
test "$pull_backend_line" -lt "$disable_line"
test "$pull_frontend_line" -lt "$disable_line"
test "$version_line" -lt "$disable_line"
test "$disable_line" -lt "$backend_line"
test "$backend_line" -lt "$backend_probe_line"
test "$backend_probe_line" -lt "$frontend_line"
test "$backend_probe_line" -lt "$readyz_line"
test "$readyz_line" -lt "$frontend_line"
for image_state in built_backend built_web tagged_backend tagged_web published_backend published_web pulled_backend pulled_web architecture_backend architecture_web revision_backend revision_web tag_backend tag_web compose_backend compose_web; do
  test -f "$registry_state/$image_state"
done
test "$(cat "$remote_root/.gitlab-vcs-cutover.state")" = "user-owned recovery metadata"
test "$(cat "$remote_root/.gitlab-vcs-cutover-abc1234-1/database.dump")" = "user-owned snapshot"
test "$(cat "$remote_root/data/uploads/existing.txt")" = "existing user upload"
grep -Fxq 'REMOTE_API_URL=http://127.0.0.1:8080' "$remote_root/.env"
! grep -Fq 'MULTICA_RELEASE_HEAD=' "$remote_root/.env"