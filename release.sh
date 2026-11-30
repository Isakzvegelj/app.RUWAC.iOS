#!/usr/bin/env bash
set -euo pipefail

intent="${1:-patch}"
[[ $# -le 1 ]] || {
  echo "Usage: $0 [ios|patch|beta|stable|minor|major]" >&2
  exit 2
}
case "$intent" in
  ios|patch|beta|stable|minor|major) ;;
  *) echo "Usage: $0 [ios|patch|beta|stable|minor|major]" >&2; exit 2 ;;
esac
[[ "$intent" == minor ]] && intent=stable

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_KEY="$(basename "$ROOT")"
cd "$ROOT"

if command -v 0rig >/dev/null 2>&1; then
  ORIG_HOME="$(0rig home)"
else
  ORIG_HOME="${ORIG_HOME:-/System/Volumes/Data/zDev/0rig}"
fi

config="$ROOT/ops/ios-store.env"
policy="$ROOT/.agents/release-policy.yaml"
controller="$ORIG_HOME/tools/release-controller.sh"
candidate_guard="$ORIG_HOME/tools/ios-release-candidate.rb"
[[ -f "$config" ]] || { echo "Missing release configuration: $config" >&2; exit 2; }
[[ -f "$policy" ]] || { echo "Missing release policy: $policy" >&2; exit 2; }
[[ -x "$controller" ]] || { echo "Deterministic release controller is unavailable: $controller" >&2; exit 2; }
[[ -x "$candidate_guard" ]] || { echo "Reviewed-candidate guard is unavailable: $candidate_guard" >&2; exit 2; }

# shellcheck disable=SC1090
source "$config"
remote_name="${IOS_GIT_REMOTE_NAME:-origin}"
branch="$(git branch --show-current)"
expected_root="$(cd "${IOS_BUILD_ROOT:?IOS_BUILD_ROOT is required}" && pwd -P)"
[[ "$ROOT" == "$expected_root" ]] || {
  echo "Release refused: run this command only from $IOS_BUILD_ROOT." >&2
  exit 3
}
[[ -n "$branch" && "$branch" == "${IOS_GIT_BRANCH:?IOS_GIT_BRANCH is required}" ]] || {
  echo "Release refused: expected branch $IOS_GIT_BRANCH, found ${branch:-detached HEAD}." >&2
  exit 3
}
[[ "$(git remote get-url "$remote_name" 2>/dev/null || true)" == "${IOS_GITHUB_REMOTE:?IOS_GITHUB_REMOTE is required}" ]] || {
  echo "Release refused: $remote_name must be $IOS_GITHUB_REMOTE." >&2
  exit 3
}

mkdir -p .agents/runtime
lock_dir=".agents/runtime/release.lock.d"
mkdir "$lock_dir" 2>/dev/null || { echo "Another release is active." >&2; exit 3; }
recovery_root="$ROOT/.agents/runtime/release-recovery"
mkdir -p "$recovery_root"
backup_dir="$(mktemp -d "$recovery_root/transaction.XXXXXX")"
release_mutated=0
release_committed=0
release_finished=0
expected_mutated_fingerprint=""
cleanup_release() {
  task_result=$?
  if (( task_result != 0 && release_mutated == 1 && release_committed == 0 && release_finished == 0 )); then
    if [[ -n "$expected_mutated_fingerprint" ]] &&
       "$candidate_guard" restore "$ROOT" "$backup_dir/candidate.tar" "$expected_mutated_fingerprint" >/dev/null; then
      echo "Release failed; restored the exact reviewed pre-release candidate." >&2
    else
      echo "Release failed and rollback was not applied because the mutation boundary was incomplete or changed." >&2
      echo "Protected recovery evidence remains at $backup_dir; do not overwrite possible owner work." >&2
      rmdir "$lock_dir" 2>/dev/null || true
      exit "$task_result"
    fi
  fi
  rm -rf "$backup_dir"
  rmdir "$lock_dir" 2>/dev/null || true
  exit "$task_result"
}
trap cleanup_release EXIT

git diff --check
"$ROOT/.agents/validate"

git fetch --tags "$remote_name" "$branch"
upstream="$(git rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || true)"
[[ -n "$upstream" ]] || { echo "Release refused: $branch has no upstream." >&2; exit 3; }
read -r behind ahead < <(git rev-list --left-right --count "$upstream...HEAD")

# Resume a release whose local annotated tag/commit exists but whose network
# push was interrupted. This is the only supported retry path.
head_tag="$(git tag --points-at HEAD --list 'v*.*.*' --sort=-version:refname | head -n 1)"
if [[ -n "$head_tag" ]] && ! git ls-remote --exit-code --tags "$remote_name" "refs/tags/$head_tag" >/dev/null 2>&1; then
  (( behind == 0 )) || { echo "Release refused: upstream advanced during an incomplete release." >&2; exit 3; }
  (( ahead == 0 )) || ORIG_IOS_RELEASE_PUSH_APPROVED=1 git push "$remote_name" "$branch"
  ORIG_IOS_RELEASE_PUSH_APPROVED=1 git push "$remote_name" "$head_tag"
  echo "Released $head_tag (resumed interrupted push)."
  exit 0
fi

(( behind == 0 )) || {
  echo "Release refused: $branch is behind $upstream." >&2
  exit 3
}

# The candidate is an exact, local-only receipt created by an approved source
# sync or explicit owner review. It binds every tracked and non-ignored file to
# the release transaction before deterministic version/changelog mutations.
"$candidate_guard" verify "$ROOT"

if [[ "$intent" == ios ]]; then
  latest="$(git tag --list 'v*.*.*i*' --sort=-version:refname | head -n 1)"
else
  latest="$(git tag --list 'v*.*.*' --sort=-version:refname | grep -Ev 'i[0-9]+$' | head -n 1)"
fi
[[ -n "$latest" ]] || latest=v0.0.0
new="$("$controller" preflight "$intent" "$latest" "$policy" "$ROOT")"
git rev-parse --verify --quiet "refs/tags/$new" >/dev/null && {
  echo "Release refused: tag $new already exists." >&2
  exit 3
}

message="$(awk '
  /^## Unreleased([[:space:]]|$)/ { active=1; next }
  active && /^## / { exit }
  active && /^[[:space:]]*-[[:space:]]+[^[:space:]]/ {
    sub(/^[[:space:]]*-[[:space:]]+/, ""); print; exit
  }
' CHANGELOG.md)"
[[ -n "$message" ]] || { echo "Release refused: missing Unreleased changelog message." >&2; exit 3; }

"$candidate_guard" backup "$ROOT" "$backup_dir/candidate.tar" >/dev/null
release_mutated=1
"$controller" sync "$new" "$policy" "$ROOT"
expected_mutated_fingerprint="$("$candidate_guard" fingerprint "$ROOT")"
awk -v version="$new" -v today="$(date +%F)" -v channel="$intent" '
  BEGIN { active=0; inserted=0; pending="" }
  function flush() {
    if (pending ~ /[^[:space:]]/ && !inserted) {
      print ""
      print "## " version " - " today " - " channel
      printf "%s", pending
      inserted=1
    }
  }
  /^## Unreleased([[:space:]]|$)/ { print "## Unreleased"; active=1; next }
  active && /^## / { flush(); active=0; print; next }
  active { if ($0 ~ /^$/ && pending == "") next; pending=pending $0 "\n"; next }
  { print }
  END { if (active) flush() }
' CHANGELOG.md > CHANGELOG.md.release-tmp
mv CHANGELOG.md.release-tmp CHANGELOG.md
expected_mutated_fingerprint="$("$candidate_guard" fingerprint "$ROOT")"

"$ORIG_HOME/bin/ios-store" generate "${IOS_RELEASE_EDIT_ROOT:-$(dirname "$ORIG_HOME")/$PROJECT_KEY}"
"$candidate_guard" verify "$ROOT" "$policy"
expected_mutated_fingerprint="$("$candidate_guard" fingerprint "$ROOT")"
"$ORIG_HOME/bin/ios-store" test "${IOS_RELEASE_EDIT_ROOT:-$(dirname "$ORIG_HOME")/$PROJECT_KEY}"
"$candidate_guard" verify "$ROOT" "$policy"
[[ "$("$candidate_guard" fingerprint "$ROOT")" == "$expected_mutated_fingerprint" ]] || {
  echo "Release refused: test/build changed the candidate after its deterministic generation step." >&2
  exit 3
}

git add -A
git diff --cached --check
git diff --quiet || { echo "Release refused: unstaged changes remain after candidate staging." >&2; exit 3; }
git diff --cached --quiet && { echo "Release refused: no tracked release changes." >&2; exit 3; }
release_tree="$(git write-tree)"
git commit -m "release: $new - $message"
git tag -a "$new" -m "$message"
[[ "$(git show -s --format=%T HEAD)" == "$release_tree" ]] || {
  echo "Release refused: committed tree differs from the reviewed staged tree." >&2
  exit 3
}
release_committed=1
ORIG_IOS_RELEASE_PUSH_APPROVED=1 git push "$remote_name" "$branch"
ORIG_IOS_RELEASE_PUSH_APPROVED=1 git push "$remote_name" "$new"
"$candidate_guard" complete "$ROOT" "$new" "$(git rev-parse HEAD)" "$release_tree" >/dev/null

if [[ -x "$ORIG_HOME/tools/report-if-enabled.sh" ]]; then
  "$ORIG_HOME/tools/report-if-enabled.sh" release-result released \
    "$new from $latest; iOS validation, commit, annotated tag, and GitHub push completed" "$ROOT" || true
fi

release_finished=1
echo "Released $new (from $latest). Apple upload remains a separate explicitly approved action."
