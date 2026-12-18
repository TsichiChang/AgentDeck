#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build dist/AgentDeck.app/Contents/MacOS
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -target "${arch}-apple-macosx14.0" -O -parse-as-library Sources/*.swift -o .build/AgentDeck
cp .build/AgentDeck dist/AgentDeck.app/Contents/MacOS/AgentDeck
cp Info.plist dist/AgentDeck.app/Contents/Info.plist

sign_identity="${AGENTDECK_CODESIGN_IDENTITY:-}"
sign_label=""
if [ -z "$sign_identity" ]; then
  # Prefer a real local Apple Development / Developer ID identity so macOS TCC
  # (Accessibility / Input Monitoring / Notifications) persists across rebuilds
  # instead of pinning to a volatile ad-hoc CDHash.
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

/usr/bin/codesign --force --sign "$sign_identity" dist/AgentDeck.app
printf '\nBuilt: %s (signed: %s)\n' "$PWD/dist/AgentDeck.app" "$sign_label"
