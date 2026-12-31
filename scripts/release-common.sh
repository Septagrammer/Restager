#!/bin/bash
# Shared release boundaries. Callers enable errexit + pipefail before sourcing.
restager_verify_app() {
  # Newer lipo rejects multiple architectures for -verify_arch. Verify each
  # slice independently so both old and new toolchains enforce the same gate.
  lipo "$1/Contents/MacOS/Restager" -verify_arch arm64 || return $?
  lipo "$1/Contents/MacOS/Restager" -verify_arch x86_64 || return $?
  codesign --verify --strict --all-architectures "$1"
}

restager_sign_app() {
  local identities identity
  identity="Apple Development"
  # An unavailable keychain is an error, not evidence that ad-hoc is wanted.
  identities="$(security find-identity -v -p codesigning)" || return $?
  RESTAGER_SIGNED_ADHOC=0
  if ! printf '%s\n' "$identities" | grep -F "$identity" >/dev/null; then
    identity="-"
    RESTAGER_SIGNED_ADHOC=1
    echo "WARNING: signing ad-hoc; Accessibility consent must be renewed after install"
  fi
  codesign --force --sign "$identity" --identifier com.pavloskliar.restager.app "$1"
}

# Only /Applications/Restager.app may stay registered with LaunchServices. Every
# other bundle with this ID (release, DMG staging, backup) let macOS 27 attach the
# Accessibility/System Protection grant to the wrong copy. Best effort.
RESTAGER_LSREGISTER="${RESTAGER_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
restager_unregister() {
  local app
  for app in "$@"; do
    [ -d "$app" ] || continue
    "$RESTAGER_LSREGISTER" -u "$app" >/dev/null 2>&1 || true
  done
}

# Per-architecture code-directory hashes; identical output means identical code.
restager_cdhashes() {
  local arch line
  for arch in arm64 x86_64; do
    line="$(codesign -dvvv --arch "$arch" "$1" 2>&1 | grep '^CDHash=')" || return 1
    printf '%s %s\n' "$arch" "$line"
  done
}

restager_clean_bundle() {
  xattr -cr "$1" || return $?
  find "$1" -name .DS_Store -type f -delete || return $?
  find "$1" -name '._*' -type f -delete
}
