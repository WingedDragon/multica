#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'
umask 077
export COPYFILE_DISABLE=1

fail() {
  printf 'build_images.sh: %s\n' "$*" >&2
  exit 1
}

if [[ $# -ne 2 ]]; then
  printf 'Usage: %s <full-commit-sha> <output-tar-path>\n' "$0" >&2
  exit 2
fi

requested_commit=$1
case "$requested_commit" in
  *[!0-9a-f]*|'') fail 'commit must be a complete lowercase SHA-1 or SHA-256 commit ID' ;;
esac
if [[ ${#requested_commit} -ne 40 && ${#requested_commit} -ne 64 ]]; then
  fail 'commit must be a complete lowercase SHA-1 or SHA-256 commit ID'
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel)
repo_root=$(cd -- "$repo_root" && pwd -P)
if ! resolved_commit=$(git -C "$repo_root" rev-parse --verify "${requested_commit}^{commit}" 2>/dev/null); then
  fail "commit does not resolve to a commit: $requested_commit"
fi
if [[ "$resolved_commit" != "$requested_commit" ]]; then
  fail "commit is not the exact full object ID: $requested_commit"
fi
if [[ $(git -C "$repo_root" rev-parse HEAD) != "$resolved_commit" ]]; then
  fail "checkout HEAD does not match requested commit $resolved_commit"
fi
if ! git -C "$repo_root" diff --quiet || ! git -C "$repo_root" diff --cached --quiet; then
  fail 'worktree or index is dirty; build only the exact committed source'
fi
if [[ -n $(git -C "$repo_root" ls-files --others --exclude-standard) ]]; then
  fail 'worktree contains untracked files; build only the exact committed source'
fi

if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  fail 'run on native Apple Silicon my-mini; frontend build must not use x86 emulation'
fi
for command_name in pnpm go docker file; do
  command -v "$command_name" >/dev/null 2>&1 || fail "required command is missing: $command_name"
done
docker buildx version >/dev/null 2>&1 || fail 'Docker Buildx is required'
docker info >/dev/null 2>&1 || fail 'Docker daemon is unavailable'

output_arg=$2
[[ -n "$output_arg" ]] || fail 'output tar path must not be empty'
if [[ "$output_arg" = /* ]]; then
  output_candidate=$output_arg
else
  output_candidate="$PWD/$output_arg"
fi
output_dir_arg=$(dirname -- "$output_candidate")
mkdir -p "$output_dir_arg"
output_dir=$(cd -- "$output_dir_arg" && pwd -P)
output_path="$output_dir/$(basename -- "$output_candidate")"
case "$output_path" in
  "$repo_root"|"$repo_root"/*) fail 'output tar must be outside the repository checkout' ;;
esac
if [[ -d "$output_path" ]]; then
  fail "output tar path is a directory: $output_path"
fi

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/multica-selfhost-images.XXXXXX")
next_env_source="$repo_root/apps/web/next-env.d.ts"
next_env_backup="$work_dir/next-env.d.ts"
archive_tmp=''
cleanup() {
  status=$?
  trap - EXIT
  if [[ -f "$next_env_backup" ]] && ! cp -p "$next_env_backup" "$next_env_source"; then
    printf 'build_images.sh: failed to restore apps/web/next-env.d.ts\n' >&2
    status=1
  fi
  if [[ -n "$archive_tmp" && -e "$archive_tmp" ]]; then
    rm -f "$archive_tmp" || status=1
  fi
  rm -rf "$work_dir" || status=1
  exit "$status"
}
trap cleanup EXIT
[[ -f "$next_env_source" ]] || fail 'apps/web/next-env.d.ts is missing'
cp -p "$next_env_source" "$next_env_backup"

backend_context="$work_dir/backend"
web_context="$work_dir/web"
mkdir -p "$backend_context/migrations" "$web_context/standalone"

printf 'Building web assets natively on %s/%s for %s\n' "$(uname -s)" "$(uname -m)" "$resolved_commit"
(
  cd "$repo_root"
  pnpm --filter @multica/web typecheck
  MULTICA_WEB_TYPECHECK_ALREADY_PASSED=1 \
    STANDALONE=true \
    NEXT_PUBLIC_APP_VERSION="$resolved_commit" \
    pnpm --filter @multica/web build
)

next_dir="$repo_root/apps/web/.next"
for required_file in BUILD_ID routes-manifest.json prerender-manifest.json; do
  [[ -s "$next_dir/$required_file" ]] || fail "frontend build did not produce $required_file"
done
standalone_source="$next_dir/standalone"
standalone_server="$standalone_source/apps/web/server.js"
[[ -s "$standalone_server" ]] || fail 'standalone Next.js server was not produced at apps/web/server.js'
[[ -d "$next_dir/static" ]] || fail 'frontend build did not produce .next/static'
[[ -d "$repo_root/apps/web/public" ]] || fail 'apps/web/public is missing'

source_context="$work_dir/committed-source"
mkdir -p "$source_context" "$web_context/standalone/apps/web/.next/static" "$web_context/standalone/apps/web/public"
git -C "$repo_root" archive --format=tar "$resolved_commit" \
  apps/web/public apps/mobile/patches patches \
  packages/core packages/ee packages/ui packages/views |
  tar -xf - -C "$source_context"
cp -R "$standalone_source/." "$web_context/standalone/"
cp -R "$next_dir/static/." "$web_context/standalone/apps/web/.next/static/"
cp -R "$source_context/apps/web/public/." "$web_context/standalone/apps/web/public/"
# Next's standalone tracing ran on Darwin. Replace its dependency trees with
# Linux/amd64 pnpm dependencies in the Dockerfile; never ship host node_modules.
find "$web_context/standalone" -name node_modules -prune -exec rm -rf {} +
find "$web_context/standalone" \( -name '.env' -o -name '.env.*' -o -name '.npmrc' \) -exec rm -rf {} +
if [[ -n $(find "$web_context/standalone" -name '*.node' -print -quit) ]]; then
  fail 'Darwin native module remained in the standalone build context'
fi

# The temporary Docker contexts are assembled from an allowlist. In particular,
# the checkout .env, Git metadata, caches, and host node_modules are never sent.
cp "$repo_root/docker/selfhost/Dockerfile.backend" "$backend_context/Dockerfile"
# The production entrypoint is shared with the existing backend image.
cp "$repo_root/docker/entrypoint.sh" "$backend_context/entrypoint.sh"
cp "$repo_root/LICENSE" "$repo_root/NOTICE" "$backend_context/"
cp -R "$repo_root/server/migrations/." "$backend_context/migrations/"

mkdir -p "$web_context/apps/web" "$web_context/apps/mobile/patches" "$web_context/patches" "$web_context/packages"
cp "$repo_root/docker/selfhost/Dockerfile.web" "$web_context/Dockerfile"
if grep -Eiq '(_auth|token|password|username|certfile|keyfile|cafile)[[:space:]]*=' "$repo_root/.npmrc"; then
  fail 'refusing to place credential-bearing .npmrc settings in the Docker context'
fi
cp "$repo_root/package.json" "$repo_root/pnpm-lock.yaml" "$repo_root/pnpm-workspace.yaml" "$repo_root/turbo.json" "$repo_root/.npmrc" "$web_context/"
cp "$repo_root/apps/web/package.json" "$repo_root/apps/web/source.config.ts" "$web_context/apps/web/"
cp -R "$source_context/apps/mobile/patches/." "$web_context/apps/mobile/patches/"
cp -R "$source_context/patches/." "$web_context/patches/"
for package in tsconfig eslint-config; do
  mkdir -p "$web_context/packages/$package"
  cp "$repo_root/packages/$package/package.json" "$web_context/packages/$package/"
done
for package in core ee ui views; do
  mkdir -p "$web_context/packages/$package"
  cp -R "$source_context/packages/$package/." "$web_context/packages/$package/"
done
cp "$repo_root/LICENSE" "$repo_root/NOTICE" "$web_context/"
# Strip any ignored pnpm links from staged sources; target-platform dependencies
# are installed inside the image instead.
find "$web_context" -name node_modules -prune -exec rm -rf {} +

for context in "$backend_context" "$web_context"; do
  if [[ -n $(find "$context" \( -name '.env' -o -name '.env.*' \) -print -quit) ]]; then
    fail 'a secret environment file was found in a Docker build context'
  fi
  if [[ -n $(find "$context" -name node_modules -print -quit) ]]; then
    fail 'host node_modules was found in a Docker build context'
  fi
done

printf 'Cross-compiling backend binaries for linux/amd64\n'
(
  cd "$repo_root/server"
  GOTOOLCHAIN=local GOOS=linux GOARCH=amd64 CGO_ENABLED=0 \
    go build -trimpath -buildvcs=false \
      -ldflags "-s -w -X main.version=$resolved_commit -X main.commit=$resolved_commit" \
      -o "$backend_context/server" ./cmd/server
  GOTOOLCHAIN=local GOOS=linux GOARCH=amd64 CGO_ENABLED=0 \
    go build -trimpath -buildvcs=false -ldflags '-s -w' \
      -o "$backend_context/migrate" ./cmd/migrate
  GOTOOLCHAIN=local GOOS=linux GOARCH=amd64 CGO_ENABLED=0 \
    go build -trimpath -buildvcs=false \
      -ldflags "-s -w -X main.version=$resolved_commit -X main.commit=$resolved_commit -X main.buildCommit=$resolved_commit" \
      -o "$backend_context/multica" ./cmd/multica
)
for binary in server migrate multica; do
  binary_file_info=$(file "$backend_context/$binary")
  case "$binary_file_info" in
    *'ELF 64-bit LSB executable, x86-64'*) ;;
    *) fail "$binary is not an ELF linux/amd64 executable: $binary_file_info" ;;
  esac
done

backend_image="multica-selfhost-backend:$resolved_commit"
web_image="multica-selfhost-web:$resolved_commit"
for image in "$backend_image" "$web_image"; do
  printf 'Building %s for linux/amd64\n' "$image"
done
docker buildx build --platform linux/amd64 --load \
  --build-arg "COMMIT=$resolved_commit" \
  --tag "$backend_image" \
  --file "$backend_context/Dockerfile" "$backend_context"
docker buildx build --platform linux/amd64 --load \
  --build-arg "COMMIT=$resolved_commit" \
  --tag "$web_image" \
  --file "$web_context/Dockerfile" "$web_context"

for image in "$backend_image" "$web_image"; do
  image_platform=$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image")
  image_revision=$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")
  [[ "$image_platform" == linux/amd64 ]] || fail "$image has unexpected platform $image_platform"
  [[ "$image_revision" == "$resolved_commit" ]] || fail "$image has unexpected revision label $image_revision"
done

cp -p "$next_env_backup" "$next_env_source" || fail 'failed to restore apps/web/next-env.d.ts before checkout verification'
if ! git -C "$repo_root" diff --quiet || ! git -C "$repo_root" diff --cached --quiet; then
  fail 'image build changed tracked source files'
fi
if [[ -n $(git -C "$repo_root" ls-files --others --exclude-standard) ]]; then
  fail 'image build created untracked files in the checkout'
fi

archive_tmp=$(mktemp "$output_dir/.$(basename -- "$output_path").tmp.XXXXXX")
docker save --output "$archive_tmp" "$backend_image" "$web_image"
mv -f "$archive_tmp" "$output_path"
archive_tmp=''
printf 'Saved linux/amd64 images for %s to %s\n' "$resolved_commit" "$output_path"
