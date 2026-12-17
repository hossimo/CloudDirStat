#!/usr/bin/env bash
# Makes a CloudDirStat release: checks main, runs the tests, and pushes the next vX.Y.Z tag.
# The tag starts the Release workflow, which builds everything and attaches it to a draft
# release with generated notes. With --wait the script then watches that build and offers
# to publish the draft; publishing starts the Winget workflow.
#
# Usage: scripts/release.sh patch|minor|major|vX.Y.Z [--wait] [--dry-run|--dryrun] [-y|--yes]
#   patch      fixes                       1.2.4 -> 1.2.5
#   minor      new features                1.2.4 -> 1.3.0
#   major      big or breaking changes     1.2.4 -> 2.0.0
#   --wait     watch the build, then ask to publish the draft
#   --dry-run  run every check and the tests, show what would happen, change nothing
#   -y         don't ask; with --wait it also publishes once the build succeeds
set -euo pipefail

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
die() { echo "error: $*" >&2; exit 1; }
confirm() { ((YES)) && return 0; read -r -p "$1 [y/N] " answer; [[ $answer == [yY]* ]]; }

BUMP="" DRY=0 YES=0 WAIT=0
for a in "$@"; do
  case "$a" in
    patch | minor | major | v[0-9]*) BUMP=$a ;;
    --dryrun | --dry-run) DRY=1 ;;
    -y | --yes) YES=1 ;;
    --wait) WAIT=1 ;;
    -h | --help) usage ;;
    *) echo "unknown argument: $a" >&2; usage 1 ;;
  esac
done
[[ -n $BUMP ]] || usage 1

command -v gh > /dev/null || die "needs the GitHub CLI (gh)"
command -v cargo > /dev/null || PATH="$HOME/.cargo/bin:$PATH"
cd "$(git rev-parse --show-toplevel)"
REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner)

# Release exactly what is on GitHub's main, nothing local.
[[ $(git branch --show-current) == main ]] || die "switch to main first"
[[ -z $(git status --porcelain) ]] || die "commit or stash your changes first"
git fetch --quiet --tags origin main
SHA=$(git rev-parse HEAD)
[[ $SHA == "$(git rev-parse origin/main)" ]] || die "main isn't the same as origin/main; pull or push first"

LAST=$(git tag -l 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)
IFS=. read -r MAJOR MINOR PATCH <<< "${LAST#v}"
case $BUMP in
  patch) TAG="v${MAJOR:-0}.${MINOR:-0}.$((${PATCH:-0} + 1))" ;;
  minor) TAG="v${MAJOR:-0}.$((${MINOR:-0} + 1)).0" ;;
  major) TAG="v$((${MAJOR:-0} + 1)).0.0" ;;
  *) TAG=$BUMP ;;
esac
[[ $TAG =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$TAG isn't vX.Y.Z"
if [[ -n $LAST ]]; then
  [[ $TAG != "$LAST" && $(printf '%s\n' "$LAST" "$TAG" | sort -V | tail -n 1) == "$TAG" ]] ||
    die "$TAG isn't newer than $LAST"
  RANGE="$LAST..HEAD"
else
  RANGE=HEAD
fi
! git rev-parse -q --verify "refs/tags/$TAG" > /dev/null || die "tag $TAG already exists"
COUNT=$(git rev-list --count --first-parent "$RANGE")
((COUNT > 0)) || die "nothing new since $LAST"

CI=$(gh run list --workflow ci.yml --commit "$SHA" --json status,conclusion \
  --jq '.[0] | select(.) | "\(.status) \(.conclusion)"')
case $CI in
  "completed success") ;;
  "completed "*) die "CI failed on ${SHA:0:7}; fix main first" ;;
  "") echo "warning: no CI run found for ${SHA:0:7}" ;;
  *) echo "warning: CI is still running on ${SHA:0:7}" ;;
esac

echo "Running the tests..."
cargo fmt --all --check
cargo test --workspace --all-features --locked --quiet

echo
echo "Release $TAG (last: ${LAST:-none}), main at ${SHA:0:7}, $COUNT changes:"
git log --oneline --no-decorate --first-parent "$RANGE" | head -n 30
echo

if ((DRY)); then
  echo "Dry run: would tag ${SHA:0:7} as $TAG and push it, starting the Release workflow."
  ((WAIT)) && echo "Then would watch the build and offer to publish the $TAG draft."
  exit 0
fi
confirm "Tag ${SHA:0:7} as $TAG and push it?" || die "stopped; nothing was changed"
git tag -a "$TAG" -m "$TAG" "$SHA"
git push --quiet origin "$TAG"
echo "Pushed $TAG. The Release workflow is building it: https://github.com/$REPO/actions/workflows/release.yml"

if ((!WAIT)); then
  echo "When it's done, publish the draft on https://github.com/$REPO/releases"
  echo "or with: gh release edit $TAG --draft=false --latest   (this also submits it to winget)"
  exit 0
fi

RUN=""
for _ in $(seq 30); do
  RUN=$(gh run list --workflow release.yml --branch "$TAG" --event push --json databaseId --jq '.[0].databaseId // empty')
  [[ -n $RUN ]] && break
  sleep 5
done
[[ -n $RUN ]] || die "no Release run for $TAG yet; check the Actions tab"
gh run watch "$RUN" --exit-status --interval 30 > /dev/null ||
  die "the Release build failed; see: gh run view $RUN --log-failed"

ASSETS=$(gh release view "$TAG" --json assets --jq '.assets[].name')
echo "The $TAG draft has these files:"
echo "$ASSETS" | sed 's/^/  /'
for arch in x64 arm64; do
  grep -qx "CloudDirStat-$TAG-windows-$arch-setup.exe" <<< "$ASSETS" ||
    die "the $arch Windows installer is missing, so winget would fail; left as a draft"
done

if ! confirm "Publish $TAG now? This also submits it to winget."; then
  echo "Left as a draft. Edit the notes and publish it on https://github.com/$REPO/releases"
  exit 0
fi
gh release edit "$TAG" --draft=false --latest > /dev/null
echo "Published: https://github.com/$REPO/releases/tag/$TAG"
echo "Winget: https://github.com/$REPO/actions/workflows/winget.yml"
