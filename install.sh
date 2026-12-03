#!/bin/bash
# Canonical verified install with retained backup and rollback.
set -euo pipefail
cd "$(dirname "$0")"
source scripts/release-common.sh

# Alternate directory supports isolated installs/tests; the bundle name is fixed.
APPLICATIONS="${RESTAGER_APPLICATIONS_DIR:-/Applications}"
test -d "$APPLICATIONS"
APPLICATIONS="$(cd "$APPLICATIONS" && pwd -P)"
test "$APPLICATIONS" != /
APP="$APPLICATIONS/Restager.app"
# Exact executable identity, not app name or any matching command-line argument.
app_pids() {
  ps -axo pid=,comm= | awk -v executable="$APP/Contents/MacOS/Restager" '
    { line=$0; sub(/^[[:space:]]*/, "", line); pid=line; sub(/[[:space:]].*/, "", pid)
      sub(/^[^[:space:]]+[[:space:]]+/, "", line)
      if (line == executable && pid ~ /^[0-9]+$/) print pid }
  '
}
stop_app() {
  local pids pid current signal_status
  pids="$(app_pids)" || return $?
  for pid in $pids; do
    current="$(app_pids)" || return $?
    if ! printf '%s\n' "$current" | grep -Fx "$pid" >/dev/null; then continue; fi
    # Use the external command so release tests replace the OS boundary, never
    # the process-selection logic or a shell built-in that could signal the host.
    if /usr/bin/env kill -TERM "$pid"; then
      :
    else
      signal_status=$?
      current="$(app_pids)" || return $?
      # A target that exited between observation and signal is already stopped.
      if printf '%s\n' "$current" | grep -Fx "$pid" >/dev/null; then return "$signal_status"; fi
    fi
  done
}
wait_for_app() {
  local wanted="$1" pids attempt
  for ((attempt=0; attempt<50; attempt++)); do
    pids="$(app_pids)" || return $?
    if [ "$wanted" = running ] && [ -n "$pids" ]; then return 0; fi
    if [ "$wanted" = stopped ] && [ -z "$pids" ]; then return 0; fi
    sleep 0.1 || return $?
  done
  return 1
}
LOCK="$APPLICATIONS/.restager-install.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "ERROR: another install owns $LOCK. If it exited, remove this empty lock and retry." >&2
  exit 1
fi
TRANSACTION=""
ACTIVATED=0
WAS_RUNNING=0
STOPPED=0
cleanup() {
  local status=$? can_restore=1 current
  trap - EXIT
  if [ "$status" -ne 0 ] && [ -n "$TRANSACTION" ]; then
    if [ "$ACTIVATED" -eq 1 ]; then
      if ! stop_app || ! wait_for_app stopped; then
        can_restore=0
        echo "ERROR: replacement could not stop; keep it in place and recover the saved previous app after stopping it manually" >&2
      fi
      if [ "$can_restore" -eq 1 ] && [ -e "$APP" ]; then
        if ! mv "$APP" "$TRANSACTION/Failed-Restager.app"; then can_restore=0; fi
      fi
    fi
    if [ "$can_restore" -eq 1 ] && [ -d "$TRANSACTION/Retired-Restager.app" ] && [ ! -e "$APP" ]; then
      if ! mv "$TRANSACTION/Retired-Restager.app" "$APP"; then can_restore=0; fi
    fi
    if [ "$can_restore" -eq 1 ] && [ "$STOPPED" -eq 1 ] && [ "$WAS_RUNNING" -eq 1 ] && [ -d "$APP" ]; then
      if ! diff -qr "$APP" "$TRANSACTION/Previous-Restager.app" || ! restager_verify_app "$APP"; then
        echo "ERROR: previous app could not be verified after rollback; recovery copy: $TRANSACTION/Previous-Restager.app" >&2
      elif current="$(app_pids)"; then
        if [ -z "$current" ]; then
          if ! open "$APP" || ! wait_for_app running; then
            echo "ERROR: previous app restored but could not restart; open $APP manually" >&2
          fi
        fi
      else
        echo "ERROR: cannot verify the previous app's running state; inspect $APP manually" >&2
      fi
    fi
    echo "Install failed. Recovery files retained: $TRANSACTION" >&2
  fi
  rmdir "$LOCK" || true
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Always build: Swift sources alone do not capture Info.plist/assets/config changes.
bash build.sh
TRANSACTION="$(mktemp -d "$APPLICATIONS/.restager-install.XXXXXX")"
CANDIDATE="$TRANSACTION/Candidate-Restager.app"
ditto dist/Restager.app "$CANDIDATE"
restager_clean_bundle "$CANDIDATE"
restager_sign_app "$CANDIDATE"
restager_verify_app "$CANDIDATE"
if [ -e "$APP" ]; then
  test -d "$APP"
  test ! -L "$APP"
  ditto "$APP" "$TRANSACTION/Previous-Restager.app"
  diff -qr "$APP" "$TRANSACTION/Previous-Restager.app"
  restager_verify_app "$TRANSACTION/Previous-Restager.app"
fi

# No running app or installed bundle has been touched before both verifications.
PIDS="$(app_pids)"
if [ -n "$PIDS" ]; then
  WAS_RUNNING=1
  # Record attempted stop first: a multi-process or interrupted stop can have
  # changed running state even when the signaling helper returns an error.
  STOPPED=1
  stop_app
  if ! wait_for_app stopped; then echo "ERROR: Restager did not stop" >&2; exit 1; fi
fi
if [ -e "$APP" ]; then mv "$APP" "$TRANSACTION/Retired-Restager.app"; fi
mv "$CANDIDATE" "$APP"
ACTIVATED=1
restager_verify_app "$APP"
if [ "$RESTAGER_SIGNED_ADHOC" -eq 1 ]; then
  # This permission change cannot be rolled back with the bundle. A failure is
  # surfaced and restores the old app; macOS may still require fresh consent.
  if ! tccutil reset Accessibility com.pavloskliar.restager.app; then
    echo "ERROR: Accessibility reset failed. Restoring the previous bundle; macOS may require fresh consent." >&2
    exit 1
  fi
fi
open "$APP"
if ! wait_for_app running; then echo "ERROR: installed Restager did not launch" >&2; exit 1; fi
echo "Installed and running: $APP"
if [ -d "$TRANSACTION/Previous-Restager.app" ]; then
  echo "Previous app retained: $TRANSACTION/Previous-Restager.app"
fi
