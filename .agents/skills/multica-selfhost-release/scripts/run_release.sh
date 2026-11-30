#!/usr/bin/env bash
set -euo pipefail

REPO="${MULTICA_REPO:-/data/workspace/multica}"
DESKTOP_HOST="${MULTICA_DESKTOP_HOST:-my-mbp}"
REMOTE_HOST="${MULTICA_REMOTE_HOST:-dj}"
REMOTE_DIR="${MULTICA_REMOTE_DIR:-/home/ubuntu/apps/multica}"
REMOTE_NAME="${MULTICA_REMOTE_NAME:-wingeddragon}"


SKIP_DEPLOY="${MULTICA_SKIP_DEPLOY:-0}"
SKIP_PACKAGE="${MULTICA_SKIP_PACKAGE:-0}"
SKIP_INSTALL="${MULTICA_SKIP_INSTALL:-0}"
SKIP_CLI_INSTALL="${MULTICA_SKIP_CLI_INSTALL:-0}"
UPSTREAM_SYNC_STRATEGY="${MULTICA_UPSTREAM_SYNC_STRATEGY:-auto}"
EXPECTED_HEAD=""
EXPECTED_COMMIT=""
EXPECTED_VERSION=""
EXPECTED_BINARY_VERSION=""

CLI_BIN="$REPO/server/bin/multica"
IMAGE_BUILDER="$REPO/.agents/skills/multica-selfhost-release/scripts/build_images.sh"
assert_release_head() {
  local actual
  actual="$(git rev-parse HEAD)"
  if [ -n "$EXPECTED_HEAD" ] && [ "$actual" != "$EXPECTED_HEAD" ]; then
    echo "Release HEAD changed after synchronization: expected $EXPECTED_HEAD, got $actual. Rerun the full release workflow." >&2
    exit 2
  fi
}


build_cli() {
  echo "==> Build multica CLI"
  local version commit date
  version="$(git describe --tags --always --dirty 2>/dev/null || echo dev)"
  commit="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
  date="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  (
    cd "$REPO/server"
    go build -ldflags "-X main.version=$version -X main.commit=$commit -X main.date=$date" -o bin/multica ./cmd/multica
  )
}

build_release_images() {
  echo "==> Build Linux/amd64 self-host images"
  assert_release_head
  if [ ! -f "$IMAGE_BUILDER" ]; then
    echo "Missing shared image builder: $IMAGE_BUILDER" >&2
    exit 3
  fi
  bash "$IMAGE_BUILDER" "$EXPECTED_HEAD"
}

install_local_cli() {
  echo "==> Local CLI install: $HOME/.local/bin/multica"
  # Rebase note: Homebrew may shadow ~/.local/bin in interactive shells on
  # this machine. Keep the uninstall before copying the freshly built CLI.
  if command -v brew >/dev/null 2>&1 && brew list --formula multica >/dev/null 2>&1; then
    brew uninstall multica
  fi
  mkdir -p "$HOME/.local/bin"
  install -m 0755 "$CLI_BIN" "$HOME/.local/bin/multica"
  local output
  output="$("$HOME/.local/bin/multica" version)"
  printf '%s\n' "$output"
  printf '%s\n' "$output" | grep -Fq "commit: $EXPECTED_COMMIT"
}

run_desktop_zsh() {
  local script="$1"
  ssh -o RequestTTY=no "$DESKTOP_HOST" "zsh -lc $(printf '%q' "$script")"
}

install_desktop_cli() {
  echo "==> Desktop CLI install on $DESKTOP_HOST"
  run_desktop_zsh '
set -euo pipefail
mkdir -p "$HOME/.local/bin"
if command -v brew >/dev/null 2>&1 && brew list --formula multica >/dev/null 2>&1; then
  brew uninstall multica
fi
'
  remote_tmp=".local/bin/multica.upload.$$"
  scp -o RequestTTY=no "$CLI_BIN" "$DESKTOP_HOST:~/$remote_tmp"
  run_desktop_zsh "chmod 0755 \"\$HOME/$remote_tmp\" && codesign --force --sign - \"\$HOME/$remote_tmp\" && mv \"\$HOME/$remote_tmp\" \"\$HOME/.local/bin/multica\" && codesign --verify --strict \"\$HOME/.local/bin/multica\" && output=\$(\"\$HOME/.local/bin/multica\" version) && printf '%s\\n' \"\$output\" && printf '%s\\n' \"\$output\" | grep -Fq 'commit: $EXPECTED_COMMIT'"
}

sync_upstream() {
  local branch="$1"
  local requested="$UPSTREAM_SYNC_STRATEGY"
  local effective="$requested"
  local remote_published=0
  local remote_ahead=0
  local remote_lookup_status=0
  local upstream_pin="${MULTICA_UPSTREAM_PIN:-}"
  local normalized_pin=""
  local resolved_pin=""

  if [ -n "$upstream_pin" ]; then
    if [[ ! "$upstream_pin" =~ ^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$ ]]; then
      echo "MULTICA_UPSTREAM_PIN must be a full 40- or 64-character commit SHA." >&2
      exit 2
    fi
    normalized_pin="$(printf '%s' "$upstream_pin" | tr '[:upper:]' '[:lower:]')"
    if ! resolved_pin="$(git rev-parse --verify "${normalized_pin}^{commit}" 2>/dev/null)"; then
      echo "MULTICA_UPSTREAM_PIN does not resolve to an existing commit: $upstream_pin." >&2
      exit 2
    fi
    if [ "$resolved_pin" != "$normalized_pin" ]; then
      echo "MULTICA_UPSTREAM_PIN must identify the commit object exactly; resolved $upstream_pin to $resolved_pin." >&2
      exit 2
    fi
    if ! git merge-base --is-ancestor "$resolved_pin" HEAD; then
      echo "MULTICA_UPSTREAM_PIN $resolved_pin is not an ancestor of HEAD; integrate and review that baseline before releasing." >&2
      exit 2
    fi
    effective="pinned"
  else
    case "$requested" in
      auto|merge|rebase) ;;
      *)
        echo "Invalid MULTICA_UPSTREAM_SYNC_STRATEGY=$requested; expected auto, merge, or rebase." >&2
        exit 2
        ;;
    esac

    git fetch upstream main --tags
  fi

  if git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    remote_published=1
    git fetch origin "$branch"
    remote_ahead="$(git rev-list --count "HEAD..origin/$branch")"
    if [ "$remote_ahead" -gt 0 ]; then
      echo "origin/$branch contains $remote_ahead commit(s) not present locally; integrate them before release." >&2
      exit 2
    fi
  else
    remote_lookup_status=$?
    if [ "$remote_lookup_status" -ne 2 ]; then
      echo "Unable to determine whether origin/$branch exists (git ls-remote exit $remote_lookup_status); aborting before history changes." >&2
      exit 2
    fi
  fi

  if [ -z "$upstream_pin" ]; then
    if git merge-base --is-ancestor upstream/main HEAD; then
      effective="none"
    elif [ "$requested" = "auto" ]; then
      if [ "$remote_published" = "1" ]; then
        effective="merge"
      else
        effective="rebase"
      fi
    fi
    echo "==> Upstream sync: $effective (requested: $requested, published: $remote_published)"
  else
    echo "==> Upstream sync: pinned baseline $resolved_pin (upstream fetch/merge disabled, published: $remote_published)"
  fi
  case "$effective" in
    none|pinned) ;;
    merge)
      git merge --no-ff upstream/main -m "chore: merge upstream/main"
      ;;
    rebase)
      git rebase upstream/main
      ;;
  esac

  if [ "$effective" = "rebase" ] && [ "$remote_published" = "1" ]; then
    git push --force-with-lease origin "$branch"
  else
    git push origin "$branch"
  fi
}

cd "$REPO"

branch="$(git rev-parse --abbrev-ref HEAD)"
if [ "$branch" = "HEAD" ]; then
  echo "Refusing to release from detached HEAD" >&2
  exit 2
fi

if [ -n "$(git status --porcelain)" ]; then
  echo "Local worktree is dirty. Commit or discard changes before release." >&2
  git status --short --branch >&2
  exit 2
fi

echo "==> Local branch: $branch"
sync_upstream "$branch"
EXPECTED_HEAD="$(git rev-parse HEAD)"
EXPECTED_COMMIT="$(git rev-parse --short HEAD)"
EXPECTED_BINARY_VERSION="$(git describe --tags --always --dirty)"
EXPECTED_VERSION="${EXPECTED_BINARY_VERSION#v}"
assert_release_head

if [ "$SKIP_CLI_INSTALL" != "1" ]; then
  assert_release_head
  build_cli
  install_local_cli
  install_desktop_cli
fi

if [ "$SKIP_DEPLOY" != "1" ]; then
  assert_release_head
  build_release_images
fi

if [ "$SKIP_DEPLOY" != "1" ]; then
  echo "==> Publish registry images from $DESKTOP_HOST, then deploy to $REMOTE_HOST:$REMOTE_DIR"
  desktop_script="$(cat <<'DESKTOP_SCRIPT'
set -euo pipefail

: "${EXPECTED_HEAD:?}"

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
wrapper_dir="$(mktemp -d "${TMPDIR:-/tmp}/multica-docker-ssh.XXXXXX")"
cleanup_docker_ssh_wrapper() {
  rm -rf -- "$wrapper_dir"
}
trap cleanup_docker_ssh_wrapper EXIT

cat >"$wrapper_dir/ssh" <<'SSH_WRAPPER'
#!/usr/bin/env bash
set -euo pipefail

ssh_args=("$@")
rewritten=0
for ((index = 0; index < ${#ssh_args[@]}; index++)); do
  if [[ "${ssh_args[index]}" == "docker system dial-stdio" ]]; then
    ssh_args[index]="/usr/local/bin/docker system dial-stdio"
    rewritten=1
    break
  fi
done
if [ "$rewritten" != "1" ]; then
  echo "Docker SSH transport command did not contain docker system dial-stdio." >&2
  exit 3
fi
exec /usr/bin/ssh "${ssh_args[@]}"
SSH_WRAPPER
chmod 0700 "$wrapper_dir/ssh"

export PATH="$wrapper_dir:$PATH"
unset DOCKER_CONTEXT
export DOCKER_HOST="ssh://my-mini"

registry="jpccr.ccs.tencentyun.com/agent-team"
backend_local="multica-selfhost-backend:$EXPECTED_HEAD"
frontend_local="multica-selfhost-web:$EXPECTED_HEAD"
backend_image="$registry/multica-backend:$EXPECTED_HEAD"
frontend_image="$registry/multica-web:$EXPECTED_HEAD"
docker tag "$backend_local" "$backend_image"
docker push "$backend_image"
docker tag "$frontend_local" "$frontend_image"
docker push "$frontend_image"
DESKTOP_SCRIPT
)"
  ssh -o RequestTTY=no "$DESKTOP_HOST" "EXPECTED_HEAD=$(printf '%q' "$EXPECTED_HEAD") bash -s" <<<"$desktop_script"
  remote_script="$(cat <<'REMOTE_SCRIPT'
set -euo pipefail

: "${REMOTE_DIR:?}"
: "${REMOTE_NAME:?}"
: "${BRANCH:?}"
: "${EXPECTED_HEAD:?}"
: "${PUBLIC_URL:?}"

probe_body=""
cleanup_remote_release() {
  [ -z "$probe_body" ] || rm -f -- "$probe_body"
}
trap cleanup_remote_release EXIT
cd "$REMOTE_DIR"

if [ ! -f "$REMOTE_DIR/.env" ]; then
  echo "Missing existing deployment environment: $REMOTE_DIR/.env" >&2
  exit 3
fi
if ! grep -Fxq 'REMOTE_API_URL=http://127.0.0.1:8080' "$REMOTE_DIR/.env"; then
  echo "Existing .env must set REMOTE_API_URL=http://127.0.0.1:8080 for host-network frontend access." >&2
  exit 3
fi
if [ ! -d "$REMOTE_DIR/data/uploads" ] || [ ! -w "$REMOTE_DIR/data/uploads" ]; then
  echo "Existing upload directory is missing or not writable: $REMOTE_DIR/data/uploads" >&2
  exit 3
fi

if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "Remote checkout has tracked local changes; refusing to update it." >&2
  exit 4
fi

git fetch "$REMOTE_NAME" "$BRANCH"
if [ "$(git rev-parse --abbrev-ref HEAD)" != "$BRANCH" ]; then
  git switch "$BRANCH" || git switch -c "$BRANCH" "$REMOTE_NAME/$BRANCH"
fi
if ! git merge --ff-only "$REMOTE_NAME/$BRANCH"; then
  echo "Remote checkout cannot fast-forward; refusing to reset or discard commits automatically." >&2
  exit 5
fi
if [ "$(git rev-parse HEAD)" != "$EXPECTED_HEAD" ]; then
  echo "Remote checkout does not match release HEAD $EXPECTED_HEAD" >&2
  exit 6
fi

compose_file="$REMOTE_DIR/docker-compose.selfhost.release.yml"
if [ ! -f "$compose_file" ]; then
  echo "Missing release Compose file: $compose_file" >&2
  exit 3
fi

sudo systemctl enable --now docker.service
if ! docker info >/dev/null 2>&1; then
  echo "Docker is not available." >&2
  exit 3
fi

registry="jpccr.ccs.tencentyun.com/agent-team"
backend_image="$registry/multica-backend:$EXPECTED_HEAD"
frontend_image="$registry/multica-web:$EXPECTED_HEAD"
for image in "$backend_image" "$frontend_image"; do
  docker pull "$image"
  architecture="$(docker image inspect --format '{{.Architecture}}' "$image")"
  if [ "$architecture" != "amd64" ]; then
    echo "Unexpected architecture for $image: $architecture (expected amd64)." >&2
    exit 3
  fi
  revision="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")"
  if [ "$revision" != "$EXPECTED_HEAD" ]; then
    echo "Unexpected release revision for $image: $revision (expected $EXPECTED_HEAD)." >&2
    exit 6
  fi
  tags="$(docker image inspect --format '{{json .RepoTags}}' "$image")"
  if ! printf '%s\n' "$tags" | grep -Fq "\"$image\""; then
    echo "Image does not have the expected registry tag $image: $tags" >&2
    exit 6
  fi
done

backend_version="$(docker run --rm --network host --entrypoint ./multica "$backend_image" version)"
printf '%s\n' "$backend_version"
if ! printf '%s\n' "$backend_version" | grep -Fq "commit: $EXPECTED_HEAD"; then
  echo "Backend image does not report the expected release commit $EXPECTED_HEAD." >&2
  exit 6
fi

echo "==> Disable the former systemd application services"
sudo systemctl disable --now multica-backend.service multica-frontend.service
for service in multica-backend.service multica-frontend.service; do
  if systemctl is-active --quiet "$service"; then
    echo "Former application service is still active: $service" >&2
    exit 4
  fi
  if systemctl is-enabled --quiet "$service"; then
    echo "Former application service is still enabled: $service" >&2
    exit 4
  fi
done

compose() {
  MULTICA_RELEASE_HEAD="$EXPECTED_HEAD" \
    MULTICA_CONTAINER_UID="$(id -u)" \
    MULTICA_CONTAINER_GID="$(id -g)" \
    docker compose --env-file "$REMOTE_DIR/.env" -f "$compose_file" "$@"
}

verify_container() {
  local service="$1"
  local image="$2"
  local container details
  container="$(compose ps -q "$service")"
  if [ -z "$container" ]; then
    echo "Compose did not create the $service container." >&2
    return 1
  fi
  details="$(docker inspect --format '{{.Config.Image}}|{{.State.Status}}' "$container")"
  if [ "$details" != "$image|running" ]; then
    echo "Unexpected $service container state/image: $details" >&2
    return 1
  fi
  printf '%s container: %s (%s)\n' "$service" "$container" "$image"
}

backend_url="http://127.0.0.1:8080"
probe_body="$(mktemp)"
backend_ready=0
echo "==> Start backend; its container entrypoint runs the schema migration before serving"
compose up -d --force-recreate backend
for attempt in {1..30}; do
  backend_container="$(compose ps -q backend)"
  if [ -n "$backend_container" ]; then
    backend_state="$(docker inspect --format '{{.State.Status}}' "$backend_container" 2>/dev/null || true)"
    if [ "$backend_state" = "exited" ] || [ "$backend_state" = "dead" ]; then
      docker logs --tail 80 "$backend_container" >&2 || true
      echo "Backend startup or schema migration failed; the former systemd services remain disabled." >&2
      exit 4
    fi
  fi
  if backend_status="$(curl --noproxy "*" --max-time 5 --silent --show-error \
    -o "$probe_body" -w "%{http_code}" -H "Content-Type: application/json" \
    -X POST "$backend_url/auth/send-code" --data "{}" 2>/dev/null)" \
    && [ "$backend_status" = "400" ] \
    && grep -Fq '"email is required' "$probe_body"; then
    backend_ready=1
    break
  fi
  sleep 1
done
if [ "$backend_ready" != "1" ]; then
  [ -z "${backend_container:-}" ] || docker logs --tail 80 "$backend_container" >&2 || true
  echo "Backend HTTP readiness check failed after startup/migration." >&2
  exit 4
fi
curl --noproxy "*" --retry 10 --retry-all-errors --retry-delay 1 --max-time 20 \
  --fail --silent --show-error "$backend_url/readyz" >/dev/null
verify_container backend "$backend_image"

echo "==> Start frontend"
compose up -d --force-recreate frontend
verify_container backend "$backend_image"
verify_container frontend "$frontend_image"

curl --noproxy "*" --retry 10 --retry-all-errors --retry-delay 1 --max-time 20 \
  --fail --silent --show-error "http://127.0.0.1:3000/" >/dev/null
curl --noproxy "*" --retry 10 --retry-all-errors --retry-delay 1 --max-time 20 \
  --fail --silent --show-error "$PUBLIC_URL/" >/dev/null
auth_status="$(curl --noproxy "*" --max-time 20 --silent --show-error \
  -o "$probe_body" -w "%{http_code}" -H "Content-Type: application/json" \
  -X POST "$PUBLIC_URL/auth/send-code" --data "{}")"
if [ "$auth_status" != "400" ] || ! grep -Fq '"email is required' "$probe_body"; then
  echo "Public API smoke failed: expected HTTP 400 email validation, got $auth_status" >&2
  cat "$probe_body" >&2
  exit 4
fi

verify_container backend "$backend_image"
verify_container frontend "$frontend_image"
for service in multica-backend.service multica-frontend.service; do
  if systemctl is-active --quiet "$service" || systemctl is-enabled --quiet "$service"; then
    echo "Former application service unexpectedly became active/enabled: $service" >&2
    exit 4
  fi
done
printf 'Deployed release commit: %s\n' "$(git rev-parse HEAD)"
REMOTE_SCRIPT
)"
  ssh -o RequestTTY=no "$REMOTE_HOST" "REMOTE_DIR=$(printf '%q' "$REMOTE_DIR") REMOTE_NAME=$(printf '%q' "$REMOTE_NAME") BRANCH=$(printf '%q' "$branch") EXPECTED_HEAD=$(printf '%q' "$EXPECTED_HEAD") PUBLIC_URL=$(printf '%q' 'https://multica.zxyh.club') bash -s" <<<"$remote_script"
fi

if [ "$SKIP_PACKAGE" != "1" ]; then
  assert_release_head
  echo "==> Local package"
  ./scripts/package.sh
fi

if [ "$SKIP_INSTALL" != "1" ]; then
  app_path="apps/desktop/dist/mac-arm64/Multica.app"
  if [ ! -d "$app_path" ]; then
    echo "Missing app bundle: $app_path" >&2
    exit 3
  fi
  echo "==> Install desktop app on $DESKTOP_HOST"
  app_archive="$(mktemp -t multica-app)"
  ditto -c -k --sequesterRsrc --keepParent "$app_path" "$app_archive"
  remote_app_archive="/tmp/multica-app-$EXPECTED_COMMIT.zip"
  scp -o RequestTTY=no "$app_archive" "$DESKTOP_HOST:$remote_app_archive"
  rm -f "$app_archive"
  run_desktop_zsh "set -e
tmp=\$(mktemp -d)
ditto -x -k '$remote_app_archive' \"\$tmp\"
version=\$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \"\$tmp/Multica.app/Contents/Info.plist\")
test \"\$version\" = '$EXPECTED_VERSION'
codesign --verify --deep --strict \"\$tmp/Multica.app\"
test -f \"\$HOME/.multica/desktop.json\"
osascript -e 'tell application \"Multica\" to quit' || true
rm -rf /Applications/Multica.app
ditto \"\$tmp/Multica.app\" /Applications/Multica.app
xattr -dr com.apple.quarantine /Applications/Multica.app || true
codesign --verify --deep --strict /Applications/Multica.app
rm -rf \"\$tmp\" '$remote_app_archive'
printf 'Installed desktop version: %s\\n' \"\$version\"
open -a /Applications/Multica.app"
fi

assert_release_head

echo "==> Verify desktop runtime config"
run_desktop_zsh 'test -f "$HOME/.multica/desktop.json"'
