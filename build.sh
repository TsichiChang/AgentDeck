#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

version_override="${AGENTDECK_VERSION:-}"
build_override="${AGENTDECK_BUILD_NUMBER:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --version)
      version_override="${2:-}"
      shift 2
      ;;
    --build)
      build_override="${2:-}"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./build.sh [--version X.Y.Z] [--build N]

Builds and signs dist/AgentDeck.app with the embedded agent-monitor runtime.
Environment variables:
  AGENTDECK_VERSION            Override CFBundleShortVersionString in built Info.plist
  AGENTDECK_BUILD_NUMBER       Override CFBundleVersion in built Info.plist
  AGENTDECK_CODESIGN_IDENTITY  Override codesign identity (default: auto-select local cert)
  AGENTDECK_EMBED_NODE         Override standalone Node.js (>= 22.5) binary path
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

mkdir -p dist/AgentDeck.app/Contents/MacOS dist/AgentDeck.app/Contents/Resources
for required in \
  "Vendor/agent-monitor/package.json" \
  "Vendor/agent-monitor/bin/agent-monitor.js" \
  "Vendor/agent-monitor/src/serve.js" \
  "Vendor/agent-monitor/src/host.js" \
  "Vendor/agent-monitor/src/setup/rpc.js" \
  "Vendor/agent-monitor/src/harnesses.json" \
  "Vendor/agent-monitor/node_modules/yaml/dist/index.js" \
  "Vendor/agent-monitor/src/observe.js" \
  "Vendor/agent-monitor/src/validators.cjs" \
  "Vendor/agent-monitor/agentdeck-fast-scanners.mjs" \
  "Vendor/agent-monitor/agentdeck-t3-agy.mjs" \
  "Vendor/agent-monitor/agentdeck-monitor-host.mjs"; do
  if [ ! -f "$required" ]; then
    echo "Missing embedded agent-monitor runtime file: $required" >&2
    exit 1
  fi
done
if [ ! -d "Vendor/agent-monitor/node_modules" ]; then
  echo "Missing embedded agent-monitor node_modules directory" >&2
  exit 1
fi

swift build -c release --product AgentDeck
bin_path="$(swift build -c release --show-bin-path)/AgentDeck"
cp "$bin_path" dist/AgentDeck.app/Contents/MacOS/AgentDeck
cp Info.plist dist/AgentDeck.app/Contents/Info.plist
if [ -n "$version_override" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version_override#v}" dist/AgentDeck.app/Contents/Info.plist
fi
if [ -n "$build_override" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${build_override}" dist/AgentDeck.app/Contents/Info.plist
fi
built_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/AgentDeck.app/Contents/Info.plist)"
built_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' dist/AgentDeck.app/Contents/Info.plist)"
rm -rf dist/AgentDeck.app/Contents/Resources/agent-monitor
cp -R Vendor/agent-monitor dist/AgentDeck.app/Contents/Resources/agent-monitor
chmod 0755 \
  dist/AgentDeck.app/Contents/Resources/agent-monitor/bin/agent-monitor.js \
  dist/AgentDeck.app/Contents/Resources/agent-monitor/agentdeck-monitor-host.mjs

# Embed standalone Node.js (>= 22.5) binary so AgentDeck runs out-of-the-box on clean macOS machines.
resolve_embed_node() {
  local cand real_cand
  local -a candidates=()
  if [ -n "${AGENTDECK_EMBED_NODE:-}" ]; then
    candidates+=("$AGENTDECK_EMBED_NODE")
  fi
  if command -v node >/dev/null 2>&1; then
    candidates+=("$(command -v node)")
  fi
  for base in \
    "$HOME/.local/share/fnm/node-versions" \
    "$HOME/Library/Application Support/fnm/node-versions" \
    "$HOME/.fnm/node-versions"; do
    if [ -d "$base" ]; then
      while IFS= read -r p; do candidates+=("$p"); done < <(ls -1d "$base"/*/installation/bin/node 2>/dev/null | sort -r)
    fi
  done
  for base in \
    "$HOME/.nvm/versions/node" \
    "$HOME/.local/share/mise/installs/node" \
    "$HOME/.volta/tools/image/node"; do
    if [ -d "$base" ]; then
      while IFS= read -r p; do candidates+=("$p"); done < <(ls -1d "$base"/*/bin/node 2>/dev/null | sort -r)
    fi
  done
  candidates+=(
    "/opt/homebrew/opt/node@24/bin/node"
    "/opt/homebrew/opt/node/bin/node"
    "/opt/homebrew/bin/node"
    "/opt/homebrew/opt/node@22/bin/node"
    "/usr/local/opt/node@24/bin/node"
    "/usr/local/bin/node"
  )

  for cand in "${candidates[@]}"; do
    [ -x "$cand" ] || continue
    real_cand="$(/usr/bin/realpath "$cand" 2>/dev/null || printf '%s' "$cand")"
    [ -x "$real_cand" ] || continue
    if "$real_cand" -e 'const [maj,min]=process.versions.node.split(".").map(Number); process.exit(maj>22||(maj===22&&min>=5)?0:1)' >/dev/null 2>&1; then
      printf '%s\n' "$real_cand"
      return 0
    fi
  done
  return 1
}

embed_node_path="$(resolve_embed_node || true)"
if [ -z "$embed_node_path" ]; then
  echo "Missing local Node.js (>= 22.5) binary required to bundle standalone agent-monitor runtime" >&2
  exit 1
fi
if /usr/bin/otool -L "$embed_node_path" | /usr/bin/tail -n +2 | /usr/bin/awk '{print $1}' | /usr/bin/grep -qvE '^(/System/Library/|/usr/lib/)'; then
  echo "Warning: Embedded Node binary ($embed_node_path) links non-system dylibs:" >&2
  /usr/bin/otool -L "$embed_node_path" >&2
  exit 1
fi
mkdir -p dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin
cp "$embed_node_path" dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node
chmod 0755 dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node

sign_identity="${AGENTDECK_CODESIGN_IDENTITY:-}"
sign_label=""
if [ -z "$sign_identity" ]; then
  # Prefer a real local Apple Development / Developer ID identity so macOS TCC
  # (Accessibility / Notifications) persists across rebuilds instead of pinning
  # to a volatile ad-hoc CDHash.
  identity_line="$(python3 - <<'PY'
import os, re, subprocess

try:
    out = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"],
        stderr=subprocess.DEVNULL,
        text=True,
    )
except Exception:
    out = ""

candidates = []
for line in out.splitlines():
    m = re.match(r'\s*\d+\)\s+([0-9A-F]{40})\s+"([^"]+)"', line)
    if not m:
        continue
    sha, name = m.group(1), m.group(2)
    if name.startswith(("Developer ID Application:", "Apple Development:")):
        candidates.append((sha, name))

if not candidates:
    raise SystemExit(0)

hints = []
for cmd in (["git", "config", "user.email"], ["git", "config", "user.name"]):
    try:
        val = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, text=True).strip()
        if val:
            hints.append(val.lower())
    except Exception:
        pass
user = os.environ.get("USER", "").lower()
if user:
    hints.append(user)

tokens = set()
for h in hints:
    tokens.add(h)
    for part in re.split(r'[^a-z0-9]+', h):
        if len(part) >= 4:
            tokens.add(part)
        # Also match 4+ char prefix/suffix alpha runs (e.g. ziqizhang -> zhang)
        for sub in re.findall(r'[a-z]{4,}', part):
            tokens.add(sub)
            if len(sub) >= 8:
                tokens.add(sub[:4])
                tokens.add(sub[-5:])

def score(item):
    _, name = item
    low = name.lower()
    pts = 100 if name.startswith("Developer ID Application:") else 50
    for t in tokens:
        if t and t in low:
            pts += 10 + len(t)
    return pts

best_sha, best_name = max(candidates, key=score)
print(f"{best_sha}\t{best_name}")
PY
)"
  if [ -n "$identity_line" ]; then
    sign_identity="${identity_line%%	*}"
    sign_label="${identity_line#*	}"
  else
    sign_identity="-"
    sign_label="ad-hoc (-)"
  fi
else
  sign_label="$sign_identity"
fi

/usr/bin/codesign --force --sign "$sign_identity" dist/AgentDeck.app/Contents/Resources/agent-monitor/runtime/bin/node
/usr/bin/codesign --force --deep --sign "$sign_identity" dist/AgentDeck.app
printf '\nBuilt: %s (v%s build %s, signed: %s, bundled node: %s)\n' "$PWD/dist/AgentDeck.app" "$built_version" "$built_build" "$sign_label" "$embed_node_path"
