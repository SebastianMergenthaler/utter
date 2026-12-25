#!/bin/bash
# Builds Utter.app, sets up its Python runtime and installs it to ~/Applications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
RUNTIME="$HOME/.utter"
VENV="$RUNTIME/venv"
APP="$HOME/Applications/Utter.app"
MODEL="${UTTER_MODEL:-mlx-community/parakeet-tdt-0.6b-v3}"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Utter needs an Apple Silicon Mac (it runs speech models with MLX)." >&2
  exit 1
fi

echo "==> Python 3.12 runtime in $VENV"
mkdir -p "$RUNTIME"
UV="$(command -v uv || true)"
if [[ -z "$UV" ]]; then
  # uv fetches a standalone Python 3.12, so nothing touches the system Python.
  [[ -x "$RUNTIME/bootstrap/bin/uv" ]] || { python3 -m venv "$RUNTIME/bootstrap" && "$RUNTIME/bootstrap/bin/python" -m pip install -q uv; }
  UV="$RUNTIME/bootstrap/bin/uv"
fi
[[ -x "$VENV/bin/python" ]] || "$UV" venv -q --python 3.12 "$VENV"
"$UV" pip install -q --python "$VENV/bin/python" -r "$ROOT/worker/requirements.txt"

echo "==> Speech model $MODEL (about 2.5 GB, first run only)"
"$VENV/bin/python" -c "from huggingface_hub import snapshot_download; snapshot_download('$MODEL')"

echo "==> Building Utter.app"
BUILD="$ROOT/build/Utter.app"
rm -rf "$BUILD"
mkdir -p "$BUILD/Contents/MacOS" "$BUILD/Contents/Resources"
swiftc -O -target arm64-apple-macos13.0 "$ROOT/app/main.swift" -o "$BUILD/Contents/MacOS/Utter" \
  -framework AppKit -framework AVFoundation -framework ServiceManagement -framework ApplicationServices
cp "$ROOT/worker/worker.py" "$BUILD/Contents/Resources/worker.py"
cp "$ROOT/app/AppIcon.icns" "$BUILD/Contents/Resources/AppIcon.icns"
sed "s|__PYTHON__|$VENV/bin/python|" "$ROOT/app/Info.plist" > "$BUILD/Contents/Info.plist"

# Signs with the local certificate from scripts/make-signing-cert.sh when it exists, so macOS keeps
# Utter's Accessibility permission across rebuilds; otherwise an ad-hoc signature.
sign_app() {
  local kc="$RUNTIME/signing.keychain-db" pass="$RUNTIME/signing.keychain-pass"
  if [[ ! -f "$kc" || ! -f "$pass" ]]; then
    codesign --force --sign - --identifier dev.utter.app "$BUILD"
    return
  fi
  local search=() line status=0
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"; line="${line%\"}"; search+=("${line#\"}")
  done < <(security list-keychains -d user)
  # codesign only finds keys in keychains on the search list, so ours joins it for this call only.
  security list-keychains -d user -s "${search[@]}" "$kc"
  security unlock-keychain -p "$(cat "$pass")" "$kc" || status=$?
  if [[ $status -eq 0 ]]; then
    codesign --force --sign "Utter Local Signing" --keychain "$kc" --identifier dev.utter.app "$BUILD" || status=$?
  fi
  security list-keychains -d user -s "${search[@]}"
  return $status
}
sign_app

echo "==> Installing to $APP"
pkill -x Utter 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$APP"
cp -R "$BUILD" "$APP"
sleep 1
open "$APP"

cat <<EOF

Utter is running (waveform icon in the menu bar).
First launch: allow Microphone, then turn Utter on under
System Settings > Privacy & Security > Accessibility.

Hold Right ⌘ and talk. Release to paste. Double-tap Right ⌘ for hands-free.
EOF
