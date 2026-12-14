#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEV_APP_NAME="${OMNIWM_DEV_APP_NAME:-OmniWM Dev}"
DEV_BUNDLE_ID="${OMNIWM_DEV_BUNDLE_ID:-com.barut.OmniWM.dev}"
DEV_IDENTITY="${OMNIWM_SIGNING_IDENTITY:-OmniWM Dev}"
INSTALL_DIR="${OMNIWM_DEV_INSTALL_DIR:-$HOME/Applications}"
RELEASE_APP="${OMNIWM_RELEASE_APP:-/Applications/OmniWM.app}"
RELEASE_BUNDLE_ID="${OMNIWM_RELEASE_BUNDLE_ID:-com.barut.OmniWM}"
DEV_APP="$INSTALL_DIR/$DEV_APP_NAME.app"

fail() {
  echo "omniwm-dev: $*" >&2
  exit 1
}

usage() {
  echo "Usage: $0 install | use dev | use release" >&2
  exit 64
}

validate_destination() {
  case "$DEV_APP_NAME" in
    ''|.|..|*/*) fail "the development app name must be a single directory name" ;;
  esac
  case "$INSTALL_DIR" in
    /*) ;;
    *) fail "OMNIWM_DEV_INSTALL_DIR must be an absolute path" ;;
  esac
  python3 - "$DEV_APP" "$RELEASE_APP" "$ROOT_DIR/dist/$DEV_APP_NAME.app" <<'PYTHON'
import os
import sys
import unicodedata


def lstat_if_exists(path):
    try:
        return os.lstat(path)
    except OSError:
        return None


def is_case_insensitive_dir(directory):
    cur = os.path.realpath(directory)
    target_stat = lstat_if_exists(cur)
    if target_stat is None:
        return False

    pc_case_sensitive = os.pathconf_names.get("PC_CASE_SENSITIVE")
    if pc_case_sensitive is None and sys.platform == "darwin":
        pc_case_sensitive = 11
    if pc_case_sensitive is not None:
        try:
            sensitive = os.pathconf(cur, pc_case_sensitive)
            if sensitive in (0, 1):
                return sensitive == 0
        except (OSError, ValueError):
            pass

    while True:
        try:
            entries = os.listdir(cur)
        except OSError:
            entries = []
        for entry in entries:
            if entry.swapcase() == entry:
                continue
            first = lstat_if_exists(os.path.join(cur, entry))
            if first is None:
                continue
            second = lstat_if_exists(os.path.join(cur, entry.swapcase()))
            return second is not None and os.path.samestat(first, second)

        parent = os.path.dirname(cur)
        if parent == cur:
            break
        parent_stat = lstat_if_exists(parent)
        if parent_stat is None or parent_stat.st_dev != target_stat.st_dev:
            break
        base = os.path.basename(cur)
        if base and base.swapcase() != base:
            cur_stat = lstat_if_exists(cur)
            alt_stat = lstat_if_exists(os.path.join(parent, base.swapcase()))
            if cur_stat is not None:
                return alt_stat is not None and os.path.samestat(cur_stat, alt_stat)
        cur = parent
    return False


def split_components(path):
    parts = []
    cur = path
    while True:
        parent, base = os.path.split(cur)
        if base:
            parts.append(base)
        if parent == cur:
            break
        cur = parent
    parts.reverse()
    return parts


def deepest_existing_prefix(parts):
    cur = os.sep
    existing = []
    for index, part in enumerate(parts):
        candidate = os.path.join(cur, part)
        st = lstat_if_exists(candidate)
        if st is None:
            return cur, existing, parts[index:]
        cur = candidate
        existing.append((part, st))
    return cur, existing, []


def candidate_paths(raw_path):
    norm_abs = os.path.normpath(os.path.abspath(raw_path))
    raw_abs = raw_path if os.path.isabs(raw_path) else os.path.join(os.getcwd(), raw_path)

    candidates = []
    seen = set()

    def add(path):
        normalized = os.path.normpath(path)
        if normalized not in seen:
            seen.add(normalized)
            candidates.append(normalized)

    add(norm_abs)
    add(os.path.realpath(raw_path))
    add(os.path.realpath(norm_abs))

    for base_path in (norm_abs, raw_abs):
        parts = split_components(base_path)
        for index in range(len(parts) + 1):
            prefix = os.sep if index == 0 else os.path.join(os.sep, *parts[:index])
            resolved_prefix = os.path.realpath(prefix)
            tail = parts[index:]
            joined = os.path.join(resolved_prefix, *tail) if tail else resolved_prefix
            add(joined)

    return tuple(candidates)


def resolved_paths_overlap(left_path, right_path):
    left_stat = lstat_if_exists(left_path)
    right_stat = lstat_if_exists(right_path)
    if left_stat is not None and right_stat is not None:
        if os.path.samestat(left_stat, right_stat):
            return True

    left_parts = split_components(left_path)
    right_parts = split_components(right_path)
    left_dir, left_existing, left_tail = deepest_existing_prefix(left_parts)
    right_dir, right_existing, right_tail = deepest_existing_prefix(right_parts)

    # Compare the shared depth where both paths exist using samestat (handles
    # case-insensitive APFS paths, bind mounts, and different spellings).
    shared_existing = min(len(left_existing), len(right_existing))
    for index in range(shared_existing):
        if not os.path.samestat(left_existing[index][1], right_existing[index][1]):
            return False

    # If one path ended inside the other's existing prefix, they overlap.
    if shared_existing == len(left_parts) or shared_existing == len(right_parts):
        return True

    # Build the remaining components past the shared existing prefix.
    if len(left_existing) > shared_existing:
        ancestor = right_dir
        left_rem = [p for p, _ in left_existing[shared_existing:]] + left_tail
        right_rem = right_tail
    elif len(right_existing) > shared_existing:
        ancestor = left_dir
        left_rem = left_tail
        right_rem = [p for p, _ in right_existing[shared_existing:]] + right_tail
    else:
        ancestor = left_dir
        left_rem = left_tail
        right_rem = right_tail

    case_insensitive = is_case_insensitive_dir(ancestor)
    if case_insensitive:
        norm = lambda s: unicodedata.normalize("NFD", s).casefold()
    else:
        norm = lambda s: s
    left_norm = [norm(p) for p in left_rem]
    right_norm = [norm(p) for p in right_rem]

    common_len = min(len(left_norm), len(right_norm))
    return left_norm[:common_len] == right_norm[:common_len]


def paths_overlap(left_path, right_path):
    left_candidates = candidate_paths(left_path)
    right_candidates = candidate_paths(right_path)
    for left_candidate in left_candidates:
        for right_candidate in right_candidates:
            if resolved_paths_overlap(left_candidate, right_candidate):
                return True
    return False


if paths_overlap(sys.argv[1], sys.argv[2]):
    sys.exit("omniwm-dev: development and release installation paths must not overlap")
if paths_overlap(sys.argv[1], sys.argv[3]):
    sys.exit("omniwm-dev: development installation and staging paths must not overlap")
PYTHON
}

read_plist_bundle_id() {
  local plist="$1"
  [ -f "$plist" ] || return 0
  if command -v plutil >/dev/null 2>&1; then
    plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true
  fi
}

bundle_ids_to_quit() {
  local seen="" id
  for id in \
    "$RELEASE_BUNDLE_ID" \
    "$DEV_BUNDLE_ID" \
    "$(read_plist_bundle_id "$RELEASE_APP/Contents/Info.plist")" \
    "$(read_plist_bundle_id "$DEV_APP/Contents/Info.plist")" \
    "$(read_plist_bundle_id "$ROOT_DIR/Info.plist")"; do
    [ -n "$id" ] || continue
    case "$seen" in
      *"|$id|"*) ;;
      *)
        seen="$seen|$id|"
        printf '%s\n' "$id"
        ;;
    esac
  done
}

quit_other_copies() {
  local ids=() id
  while IFS= read -r id; do
    [ -n "$id" ] && ids+=("$id")
  done < <(bundle_ids_to_quit)
  osascript -l JavaScript - "${1:-}" "${ids[@]}" <<'JAVASCRIPT'
ObjC.import("AppKit");
function run(args) {
    const keepPath = args[0] ? ObjC.unwrap($(args[0]).stringByStandardizingPath.stringByResolvingSymlinksInPath) : null;
    let keptPID = 0;
    for (const identifier of args.slice(1)) {
        const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(identifier);
        for (let index = 0; index < apps.count; index++) {
            const app = apps.objectAtIndex(index);
            const bundleURL = app.bundleURL;
            const appPath = bundleURL ? ObjC.unwrap(bundleURL.path.stringByResolvingSymlinksInPath) : null;
            if (keepPath && appPath === keepPath) {
                keptPID = app.processIdentifier;
            } else if (!app.terminate) {
                throw new Error("Could not quit " + identifier + "; quit it manually and try again.");
            }
        }
    }
    return keptPID;
}
JAVASCRIPT
}

wait_for_no_other_omniwm() {
  local keep_pid="${1:-0}" uid pids status attempt
  uid="$(id -u)"
  for ((attempt = 0; attempt < 40; attempt++)); do
    if pids="$(pgrep -u "$uid" -x OmniWM)"; then
      [ "$pids" = "$keep_pid" ] && return 0
    else
      status=$?
      [ "$status" -eq 1 ] && return 0
      fail "could not inspect running OmniWM processes"
    fi
    sleep 0.25
  done
  fail "an OmniWM process is still running; quit it manually and try again"
}

seed_settings() {
  local config_base="${XDG_CONFIG_HOME:-$HOME/.config}"
  case "$config_base" in
    /*) ;;
    *) config_base="$HOME/.config" ;;
  esac
  local source="$config_base/omniwm/settings.luau"
  local destination="$config_base/omniwm-dev"
  if [ ! -e "$destination" ]; then
    mkdir -p "$destination"
    if [ -f "$source" ]; then
      cp -L "$source" "$destination/settings.luau"
      echo "omniwm-dev: copied settings to $destination/settings.luau"
    fi
  fi
}

open_copy() {
  local command=(open) key value
  for key in XDG_CONFIG_HOME XDG_STATE_HOME OMNIWM_SOCKET; do
    if value="$(printenv "$key")"; then
      command+=(--env "$key=$value")
    fi
  done
  "${command[@]}" "$1"
}

install_dev() {
  validate_destination
  OMNIWM_APP_NAME="$DEV_APP_NAME" \
  OMNIWM_BUNDLE_ID="$DEV_BUNDLE_ID" \
  OMNIWM_SIGNING_IDENTITY="$DEV_IDENTITY" \
    "$ROOT_DIR/Scripts/package-app.sh" debug dev

  quit_other_copies >/dev/null
  wait_for_no_other_omniwm
  seed_settings
  mkdir -p "$INSTALL_DIR"
  validate_destination
  rm -rf "$DEV_APP"
  mv "$ROOT_DIR/dist/$DEV_APP_NAME.app" "$DEV_APP"
  echo "omniwm-dev: installed $DEV_APP"
  open_copy "$DEV_APP"
}

use_copy() {
  local app keep_pid
  case "${1:-}" in
    dev) app="$DEV_APP" ;;
    release) app="$RELEASE_APP" ;;
    *) usage ;;
  esac
  [ -d "$app" ] || fail "$app is missing; run 'make dev-install' to build Dev"
  keep_pid="$(quit_other_copies "$app")"
  wait_for_no_other_omniwm "$keep_pid"
  open_copy "$app"
}

case "${1:-}" in
  install) install_dev ;;
  use) use_copy "${2:-}" ;;
  *) usage ;;
esac
