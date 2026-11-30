#!/bin/bash
# --- irnbru
# policies:
#   gh: write
#   git-ssh: write
#   gpg-signing: local-write
# secrets:
#   - keyring/apple-notarization/mxcl@me.com
# ---
if [[ -z ${BRU_RUN:-} ]] && command -v bru >/dev/null 2>&1; then
  exec bru run "$0" "$@"
fi
set -euo pipefail
export -n APPLE_PASSWORD

root="$(cd "$(dirname "${AV_SCRIPT_PATH:-$0}")/.." && pwd)"

usage() {
  echo 'Usage: scripts/publish.sh [--clobber]'
}
clobber=false
while (($#)); do
  case "$1" in
    --clobber) clobber=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 64 ;;
  esac
  shift
done

source "$root/scripts/build-app.bash"

latest_release_tag() {
  local release_tag
  release_tag="$(
    gh release list \
      --exclude-drafts \
      --limit 1 \
      --json tagName \
      --jq '.[0].tagName'
  )" || die "Unable to list GitHub releases"
  [[ -n "$release_tag" && "$release_tag" != "null" ]] || return 1
  printf '%s\n' "$release_tag"
}

ensure_git_tag_available() {
  local tag="$1"
  git -C "$root" rev-parse --verify --quiet "$tag^{commit}" >/dev/null && return 0
  git -C "$root" fetch --quiet origin "refs/tags/$tag:refs/tags/$tag" ||
    die "Unable to fetch release tag $tag"
}

version_gt() {
  local left="$1" right="$2"
  local left_major left_minor left_patch right_major right_minor right_patch

  [[ "$left" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$right" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "Release publishing requires X.Y.Z versions"
  IFS=. read -r left_major left_minor left_patch <<<"$left"
  IFS=. read -r right_major right_minor right_patch <<<"$right"

  if ((10#$left_major != 10#$right_major)); then
    ((10#$left_major > 10#$right_major))
  elif ((10#$left_minor != 10#$right_minor)); then
    ((10#$left_minor > 10#$right_minor))
  else
    ((10#$left_patch > 10#$right_patch))
  fi
}

ensure_release_worktree_state() {
  git -C "$root" diff --cached --quiet ||
    die "Index has staged changes; commit or stash them before publishing"
  git -C "$root" diff --quiet -- Package.swift ||
    die "Package.swift has unstaged changes; commit or stash them before publishing"
}

generate_release_plan() {
  local current_version="$1"
  local plan_path notes_path version_path previous_tag compare_range prompt target_ref

  require_tool codex
  require_tool gh

  plan_path="$(mktemp "${TMPDIR:-/tmp}/pmm-release-plan.XXXXXX")"
  notes_path="$(mktemp "${TMPDIR:-/tmp}/pmm-release-notes.XXXXXX")"
  version_path="$(mktemp "${TMPDIR:-/tmp}/pmm-release-version.XXXXXX")"
  target_ref="$(git -C "$root" rev-parse HEAD)"

  if previous_tag="$(latest_release_tag)"; then
    ensure_git_tag_available "$previous_tag"
    compare_range="$previous_tag..$target_ref"
    prompt="Plan the next Package Manager Manager release.

Repository: $root
Previous release tag: $previous_tag
Current version: $current_version
Compare range: $compare_range

Inspect the git history and diff for that range. Choose the next SemVer version based on the changes since the previous release.
Use patch for compatible fixes, minor for new user-visible behavior, and major only for intentional breaking changes.
Write concise GitHub release notes in Markdown focused on behavior, fixes, user-visible improvements, packaging, and operational changes.
Do not edit files or create commits.
Output exactly this format, with no code fence, no title, no preamble, no commit hashes, no contributor list, and no GitHub auto-generated notes references:
1. Release Notes
<release notes markdown>
2. New Semantic Version
<X.Y.Z>"
  else
    prompt="Plan the initial Package Manager Manager release.

Repository: $root
Current version: $current_version
Target ref: $target_ref

Inspect the repository and recent git history. Choose the next SemVer version.
Write concise GitHub release notes in Markdown focused on behavior, fixes, user-visible improvements, packaging, and operational changes.
Do not edit files or create commits.
Output exactly this format, with no code fence, no title, no preamble, no commit hashes, no contributor list, and no GitHub auto-generated notes references:
1. Release Notes
<release notes markdown>
2. New Semantic Version
<X.Y.Z>"
  fi

  printf '%s\n' "Generating release plan with Codex" >&2
  codex exec \
    --cd "$root" \
    --sandbox read-only \
    --config approval_policy=\"never\" \
    --color never \
    --ephemeral \
    --output-last-message "$plan_path" \
    "$prompt" \
    >&2 || die "Codex release planning failed"

  [[ -s "$plan_path" ]] || die "Codex generated an empty release plan"

  awk '
    /^[[:space:]]*(1\.)?[[:space:]]*Release Notes[[:space:]]*$/ { in_notes = 1; next }
    /^[[:space:]]*(2\.)?[[:space:]]*New Semantic Version[[:space:]]*$/ { exit }
    in_notes { print }
  ' "$plan_path" >"$notes_path"

  awk '
    /^[[:space:]]*(2\.)?[[:space:]]*New Semantic Version[[:space:]]*$/ { in_version = 1; next }
    in_version && match($0, /[0-9]+\.[0-9]+\.[0-9]+/) {
      print substr($0, RSTART, RLENGTH)
      exit
    }
  ' "$plan_path" >"$version_path"

  [[ -s "$notes_path" ]] || die "Codex release plan did not include release notes"
  [[ -s "$version_path" ]] || die "Codex release plan did not include an X.Y.Z version"

  printf '%s\n' "1. Release Notes" >&2
  sed 's/^/  /' "$notes_path" >&2
  printf '%s\n' "2. New Semantic Version" >&2
  sed 's/^/  /' "$version_path" >&2

  printf '%s\n%s\n' "$notes_path" "$version_path"
}

bump_package_version() {
  local new_version="$1"

  [[ "$new_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "Release publishing requires an X.Y.Z version, got: $new_version"

  VERSION="$new_version" perl -0pi -e '
    my $version = $ENV{VERSION};
    s/^let appVersion = "[0-9]+\.[0-9]+\.[0-9]+"$/let appVersion = "$version"/m
      or die "Unable to update appVersion in Package.swift\n";
  ' "$root/Package.swift"
}

commit_release_version() {
  local new_version="$1"
  local tag="v$new_version"

  git -C "$root" add Package.swift
  git -C "$root" diff --cached --quiet &&
    die "Release version file was unchanged after version bump"

  git -C "$root" commit -m "$tag" >&2
}

push_current_branch() {
  local branch

  branch="$(git -C "$root" rev-parse --abbrev-ref HEAD)"
  [[ "$branch" != "HEAD" ]] || die "Cannot push release commit from detached HEAD"
  if ! git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' >/dev/null 2>&1; then
    git -C "$root" remote get-url origin >/dev/null 2>&1 ||
      die "Current branch has no upstream and no origin remote"
    git -C "$root" push --set-upstream origin "$branch" >&2
    return
  fi
  git -C "$root" push >&2
}

force_push_release_tag() {
  local tag="$1"

  git -C "$root" remote get-url origin >/dev/null 2>&1 ||
    die "A git origin remote is required to force-push $tag"
  git -C "$root" tag -f "$tag" HEAD >&2
  git -C "$root" push --force origin "refs/tags/$tag" >&2
}

require_tool create-dmg
require_tool curl
[[ -n "${POSTHOG_API_KEY:-}" ]] || die "Set POSTHOG_API_KEY in the environment for publishing"
require_tool git
require_tool gh
git -C "$root" rev-parse --is-inside-work-tree >/dev/null ||
  die "scripts/publish.sh must run inside a git repository"
git -C "$root" rev-parse --verify HEAD >/dev/null 2>&1 ||
  die "Create an initial commit before publishing"
if ! git -C "$root" remote get-url origin >/dev/null 2>&1 && [[ -z "${GH_REPO:-}" ]]; then
  die "Set a git origin remote or GH_REPO before publishing"
fi

APPLE_USERNAME=${APPLE_USERNAME:-mxcl@me.com}
if [[ -z ${APPLE_PASSWORD:-} && -n ${BRU_RUN:-} ]]; then
  APPLE_PASSWORD=$(/opt/bru/bin/keyring get apple-notarization "$APPLE_USERNAME")
fi
: "${APPLE_PASSWORD:?set APPLE_PASSWORD or run with IrnBru}"
if [[ -z "${APPLE_TEAM_ID:-}" && "$sign_identity" =~ \(([A-Z0-9]+)\)$ ]]; then
  export APPLE_TEAM_ID="${BASH_REMATCH[1]}"
fi
export APPLE_TEAM_ID="${APPLE_TEAM_ID:-${DEVELOPMENT_TEAM:-}}"
if [[ -z "$APPLE_TEAM_ID" ]]; then
  printf '%s\n' 'APPLE_TEAM_ID or DEVELOPMENT_TEAM is required for publishing' >&2
  exit 64
fi
if [[ "$sign_identity" == "-" ]]; then
  printf '%s\n' 'CODESIGN_IDENTITY is required for publishing' >&2
  exit 64
fi

ensure_release_worktree_state
if ! $clobber; then
  current_version="$(package_version)"
  [[ -n "$current_version" ]] || die "Unable to read appVersion from Package.swift"
  release_plan="$(generate_release_plan "$current_version")"
  release_notes_path="$(printf '%s\n' "$release_plan" | sed -n '1p')"
  version_path="$(printf '%s\n' "$release_plan" | sed -n '2p')"
  planned_version="$(<"$version_path")"

  version_gt "$planned_version" "$current_version" ||
    die "Codex proposed $planned_version, which is not newer than current version $current_version"
  if git -C "$root" rev-parse --verify --quiet "v$planned_version^{commit}" >/dev/null; then
    die "Tag v$planned_version already exists"
  fi

  bump_package_version "$planned_version"
  version="$planned_version"
  commit_release_version "$planned_version"
  release_target="$(git -C "$root" rev-parse HEAD)"
  push_current_branch
fi

dmg_path="${DMG_PATH:-$root/dist/package-manager-manager-$version.dmg}"
codesign_args=(--force --sign "$sign_identity" --options runtime --timestamp)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
dmg_root="$work/dmg"
app="$dmg_root/$app_name.app"
build_app "$app" "$POSTHOG_API_KEY"

mkdir -p "$(dirname "$dmg_path")"
create-dmg \
  --volname "$app_name" \
  --window-size 500 300 \
  --icon-size 128 \
  --icon "$app_name.app" 125 120 \
  --app-drop-link 375 120 \
  --codesign "$sign_identity" \
  --overwrite \
  "$dmg_path" \
  "$dmg_root"

xcrun notarytool submit \
  --apple-id "${APPLE_USERNAME}" \
  --team-id "${APPLE_TEAM_ID}" \
  --password "${APPLE_PASSWORD}" \
  --wait \
  "$dmg_path"
xcrun stapler staple "$dmg_path"

tag="${RELEASE_TAG:-v$version}"
if $clobber; then
  force_push_release_tag "$tag"
  gh release upload "$tag" "$dmg_path" --clobber
else
  gh release create "$tag" "$dmg_path" \
    --target "$release_target" \
    --title "$app_name $version" \
    --notes-file "$release_notes_path"
fi
