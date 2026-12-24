#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

usage() {
  cat <<'EOF'
Usage: ./scripts/release.sh <version> [options]

Build, sign, package, tag, and publish a macOS GitHub Release for AgentDeck.

Arguments:
  <version>              SemVer version, e.g. 0.2.0 or v0.2.0 (supports -rc.1 prerelease)

Options:
  --build <num>          Override CFBundleVersion (default: git commit count)
  --notes-file <path>    Use custom release notes file instead of --generate-notes
  --prerelease           Mark GitHub Release as prerelease (auto-set if version has '-')
  --draft                Create GitHub Release as a draft
  --install              Install the built release into /Applications/AgentDeck.app
  --dry-run              Build, sign, package, and verify locally without committing/pushing/publishing
  --allow-dirty          Allow running with uncommitted changes (for local dry runs / testing)
  --allow-branch         Allow releasing from a branch other than main
  --skip-tests           Skip ./test.sh before building
  -h, --help             Show this help message
EOF
}

if [ "$#" -lt 1 ]; then
  usage >&2
  exit 1
fi

RAW_VERSION=""
BUILD_NUMBER=""
NOTES_FILE=""
PRERELEASE=0
DRAFT=0
INSTALL_LOCAL=0
DRY_RUN=0
ALLOW_DIRTY=0
ALLOW_BRANCH=0
SKIP_TESTS=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --build)
      BUILD_NUMBER="${2:-}"
      shift 2
      ;;
    --notes-file)
      NOTES_FILE="${2:-}"
      shift 2
      ;;
    --prerelease)
      PRERELEASE=1
      shift
      ;;
    --draft)
      DRAFT=1
      shift
      ;;
    --install)
      INSTALL_LOCAL=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --allow-dirty)
      ALLOW_DIRTY=1
      shift
      ;;
    --allow-branch)
      ALLOW_BRANCH=1
      shift
      ;;
    --skip-tests)
      SKIP_TESTS=1
      shift
      ;;
    -*)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [ -n "$RAW_VERSION" ]; then
        echo "Unexpected extra argument: $1" >&2
        usage >&2
        exit 1
      fi
      RAW_VERSION="$1"
      shift
      ;;
  esac
done

VERSION="${RAW_VERSION#v}"
if ! printf '%s' "$VERSION" | /usr/bin/grep -qE '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
  echo "Invalid version '$RAW_VERSION'. Expected SemVer such as 0.2.0 or v0.2.0-rc.1." >&2
  exit 1
fi
TAG="v${VERSION}"
if printf '%s' "$VERSION" | /usr/bin/grep -q '-'; then
  PRERELEASE=1
fi

if [ -n "$NOTES_FILE" ] && [ ! -f "$NOTES_FILE" ]; then
  echo "Release notes file not found: $NOTES_FILE" >&2
  exit 1
fi

if [ "$DRY_RUN" -eq 0 ] && [ "$ALLOW_DIRTY" -eq 0 ]; then
  if [ -n "$(git status --porcelain)" ]; then
    echo "Working tree is not clean. Commit or stash changes first (or pass --dry-run)." >&2
    git status -sb >&2
    exit 1
  fi
fi

if [ "$DRY_RUN" -eq 0 ]; then
  BRANCH="$(git rev-parse --abbrev-ref HEAD)"
  if [ "$ALLOW_BRANCH" -eq 0 ] && [ "$BRANCH" != "main" ]; then
    echo "Releases must run from the 'main' branch (current: ${BRANCH}). Switch to main or pass --allow-branch." >&2
    exit 1
  fi
  echo "==> Checking remote ${BRANCH} sync"
  git fetch origin "$BRANCH"
  if git rev-parse -q --verify "refs/remotes/origin/${BRANCH}" >/dev/null 2>&1; then
    if ! git merge-base --is-ancestor "origin/${BRANCH}" HEAD; then
      echo "Local ${BRANCH} is behind origin/${BRANCH}. Pull/rebase first so main stays up to date." >&2
      exit 1
    fi
  fi
  if git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null 2>&1; then
    echo "Git tag ${TAG} already exists locally." >&2
    exit 1
  fi
  if git ls-remote --exit-code --tags origin "refs/tags/${TAG}" >/dev/null 2>&1; then
    echo "Git tag ${TAG} already exists on origin." >&2
    exit 1
  fi
  if ! command -v gh >/dev/null 2>&1; then
    echo "GitHub CLI (gh) is required to publish a release." >&2
    exit 1
  fi
  gh auth status >/dev/null
fi

CURRENT_PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
CURRENT_PLIST_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)"
COMMIT_COUNT="$(git rev-list --count HEAD)"
if [ -z "$BUILD_NUMBER" ]; then
  if [ "$DRY_RUN" -eq 0 ] && [ "$CURRENT_PLIST_VERSION" != "$VERSION" ]; then
    BUILD_NUMBER="$((COMMIT_COUNT + 1))"
  else
    BUILD_NUMBER="$COMMIT_COUNT"
  fi
fi
if ! printf '%s' "$BUILD_NUMBER" | /usr/bin/grep -qE '^[0-9]+$'; then
  echo "Invalid build number '$BUILD_NUMBER'. Expected an integer." >&2
  exit 1
fi

if [ "$SKIP_TESTS" -eq 0 ]; then
  echo "==> Running ./test.sh"
  ./test.sh
fi

if [ "$DRY_RUN" -eq 0 ]; then
  if [ "$CURRENT_PLIST_VERSION" != "$VERSION" ] || [ "$CURRENT_PLIST_BUILD" != "$BUILD_NUMBER" ]; then
    echo "==> Updating Info.plist to ${VERSION} (build ${BUILD_NUMBER})"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" Info.plist
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" Info.plist
    git add Info.plist
    git commit -m "chore: release ${TAG}"
  fi
fi

echo "==> Building AgentDeck ${TAG} (build ${BUILD_NUMBER})"
AGENTDECK_VERSION="$VERSION" AGENTDECK_BUILD_NUMBER="$BUILD_NUMBER" ./build.sh

APP_PATH="$ROOT_DIR/dist/AgentDeck.app"
/usr/bin/codesign --verify --deep --strict "$APP_PATH"

BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Contents/Info.plist")"
if [ "$BUILT_VERSION" != "$VERSION" ] || [ "$BUILT_BUILD" != "$BUILD_NUMBER" ]; then
  echo "Version mismatch in built app: expected ${VERSION} (${BUILD_NUMBER}), got ${BUILT_VERSION} (${BUILT_BUILD})." >&2
  exit 1
fi

ARCHS="$(/usr/bin/lipo -archs "$APP_PATH/Contents/MacOS/AgentDeck" 2>/dev/null || uname -m)"
if printf '%s' "$ARCHS" | /usr/bin/grep -q 'arm64' && printf '%s' "$ARCHS" | /usr/bin/grep -q 'x86_64'; then
  ARCH_LABEL="universal"
elif printf '%s' "$ARCHS" | /usr/bin/grep -q 'arm64'; then
  ARCH_LABEL="arm64"
elif printf '%s' "$ARCHS" | /usr/bin/grep -q 'x86_64'; then
  ARCH_LABEL="x86_64"
else
  ARCH_LABEL="$(uname -m)"
fi

RELEASE_DIR="$ROOT_DIR/dist/release/${TAG}"
rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"

ZIP_NAME="AgentDeck-${TAG}-macos-${ARCH_LABEL}.zip"
ZIP_PATH="$RELEASE_DIR/$ZIP_NAME"
SHA_PATH="$RELEASE_DIR/SHA256SUMS.txt"

echo "==> Packaging ${ZIP_NAME}"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Generating SHA256SUMS.txt"
(cd "$RELEASE_DIR" && /usr/bin/shasum -a 256 "$ZIP_NAME" > SHA256SUMS.txt)
cat "$SHA_PATH"

if [ "$DRY_RUN" -eq 0 ]; then
  BRANCH="$(git rev-parse --abbrev-ref HEAD)"
  echo "==> Pushing ${BRANCH} first so main is up to date"
  git push origin "$BRANCH"
  LOCAL_HEAD="$(git rev-parse HEAD)"
  REMOTE_HEAD="$(git ls-remote --exit-code origin "refs/heads/${BRANCH}" | cut -f1)"
  if [ "$LOCAL_HEAD" != "$REMOTE_HEAD" ]; then
    echo "Remote ${BRANCH} (${REMOTE_HEAD}) does not match local HEAD (${LOCAL_HEAD}). Aborting before tagging/publishing." >&2
    exit 1
  fi

  echo "==> Tagging ${TAG} and pushing tag"
  git tag -a "$TAG" -m "AgentDeck ${TAG}"
  git push origin "$TAG"

  echo "==> Publishing GitHub Release ${TAG}"
  GH_ARGS=(release create "$TAG" "$ZIP_PATH" "$SHA_PATH" --title "AgentDeck ${TAG}")
  if [ -n "$NOTES_FILE" ]; then
    GH_ARGS+=(--notes-file "$NOTES_FILE")
  else
    GH_ARGS+=(--generate-notes)
  fi
  if [ "$PRERELEASE" -eq 1 ]; then
    GH_ARGS+=(--prerelease)
  fi
  if [ "$DRAFT" -eq 1 ]; then
    GH_ARGS+=(--draft)
  fi
  RELEASE_URL="$(gh "${GH_ARGS[@]}")"
  echo "Published: ${RELEASE_URL}"
else
  echo "==> Dry run complete (not committed, tagged, or published)"
  echo "Archive: ${ZIP_PATH}"
  echo "Checksums: ${SHA_PATH}"
fi

if [ "$INSTALL_LOCAL" -eq 1 ]; then
  echo "==> Installing to /Applications/AgentDeck.app"
  if pgrep -x AgentDeck >/dev/null 2>&1; then
    /usr/bin/osascript -e 'tell application "AgentDeck" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 40); do
      pgrep -x AgentDeck >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  rm -rf /Applications/AgentDeck.app
  /usr/bin/ditto "$APP_PATH" /Applications/AgentDeck.app
  /usr/bin/codesign --verify --deep --strict /Applications/AgentDeck.app
  /usr/bin/open -a /Applications/AgentDeck.app
  echo "Installed and launched /Applications/AgentDeck.app (${VERSION}, build ${BUILD_NUMBER})"
fi
