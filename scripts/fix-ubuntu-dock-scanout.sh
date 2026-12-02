#!/usr/bin/env bash
#
# fix-ubuntu-dock-scanout.sh
#
# Fix the Ubuntu Dock flickering/disappearing when it is revealed over a
# maximized window while Hide Top Bar has auto-hidden the top panel.
#
# Root cause: Mutter direct scanout (a.k.a. unredirect). With the top bar
# hidden, a maximized window covers the whole monitor, so Mutter can send it
# straight to the display and bypass composition. The dock's show animation
# is painted once, then the client surface paints over it. Input still works,
# you just do not see the dock.
#
# Ubuntu Dock 109 only inhibits unredirection when the monitor is in real
# fullscreen (see `inhibitsUnredirection` in docking.js), not for maximized
# windows whose top bar is hidden. Hide Top Bar already has its own
# inhibition for the panel, which is why the panel is fine and only the dock
# glitches.
#
# The fix is one condition: also inhibit unredirection while the dock is
# visible with autohide enabled.
#
#     return !!this._monitor?.inFullscreen || this.autohideEnabled;
#
# It keeps direct scanout active the rest of the time (the dock is hidden):
# it is not the global "disable unredirect" workaround, so there is no
# permanent performance/power cost.
#
# Usage:
#   ./fix-ubuntu-dock-scanout.sh [apply] [--system|--user]
#   ./fix-ubuntu-dock-scanout.sh status
#   ./fix-ubuntu-dock-scanout.sh check [--system|--user]
#   ./fix-ubuntu-dock-scanout.sh undo [--system|--user] [--force]
#
# Modes:
#   --system  (default) Patch the packaged extension in /usr/share via sudo.
#             The patch lives where the extension lives; a package update
#             replaces it, so just re-run the script after updating
#             gnome-shell-ubuntu-extensions.
#   --user    Copy the extension to ~/.local/share/gnome-shell/extensions
#             and patch the copy. No root needed, but the copy shadows the
#             packaged extension (Ubuntu updates are ignored) until you run
#             `undo`.
#
# Log out and back in after apply/undo: GNOME loads extension JavaScript
# only when the session starts.
#
# Upstream: ubuntu/dash-to-dock#2749, proposed fix in #2753.

set -euo pipefail

UUID="ubuntu-dock@ubuntu.com"
SYS_DIR="/usr/share/gnome-shell/extensions/$UUID"
USER_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$UUID"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/ubuntu-dock-scanout"
SYS_FILE="$SYS_DIR/docking.js"
SYS_BAK="$STATE_DIR/docking.js.orig"
SYS_MD5="$STATE_DIR/docking.js.patched.md5"
USER_MARKER="$USER_DIR/.scanout-fix"

TARGET='return !!this._monitor?.inFullscreen;'
FIXED='return !!this._monitor?.inFullscreen || this.autohideEnabled;'

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
note() { printf '%s\n' "$*"; }

usage() {
    cat <<'EOF'
fix-ubuntu-dock-scanout.sh - Ubuntu Dock + Hide Top Bar direct-scanout fix

Usage:
  fix-ubuntu-dock-scanout.sh [apply] [--system|--user]
  fix-ubuntu-dock-scanout.sh status
  fix-ubuntu-dock-scanout.sh check [--system|--user]
  fix-ubuntu-dock-scanout.sh undo [--system|--user] [--force]

Actions:
  apply    Patch the dock (default when no action is given).
  status   Show patch state, which copy GNOME will load, and dock settings.
  check    Exit 0 if the fix is in place, 1 otherwise.
  undo     Revert the patch.

Modes:
  --system  (default) Patch /usr/share/gnome-shell/extensions/ubuntu-dock@ubuntu.com/docking.js
            via sudo. Package updates replace it: re-run `apply` afterwards.
  --user    Patch a copy in ~/.local/share/gnome-shell/extensions instead.
            No root, but the copy shadows the packaged extension until `undo`.

Notes:
  - Run it as your normal user, never with sudo: the script calls sudo itself
    and keeps its backup under your home. Running the whole script with sudo
    would put the backup in /root and break `undo`.
  - Log out and back in after apply/undo.
  - This only inhibits direct scanout while the dock is visible; it does NOT
    disable unredirect globally, so there is no permanent performance hit.
  - Keep the `unredirect@vaina.lt` extension disabled: that one is the global
    workaround and costs performance.
EOF
}

file_has_fix() {
    [[ -f "$1" ]] && grep -qF -- "$FIXED" "$1"
}

file_has_target() {
    [[ -f "$1" ]] && grep -qF -- "$TARGET" "$1"
}

dock_version() {
    local meta="$1/metadata.json"
    [[ -f "$meta" ]] || return 0
    sed -n 's/.*"version"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$meta" | head -n1
}

user_extensions_allowed() {
    [[ "$(gsettings get org.gnome.shell allow-extension-installation 2>/dev/null || echo true)" == "true" ]]
}

effective_file() {
    if [[ -d "$USER_DIR" ]] && user_extensions_allowed; then
        printf '%s\n' "$USER_DIR/docking.js"
    else
        printf '%s\n' "$SYS_FILE"
    fi
}

syntax_check() {
    local file="$1"
    command -v node >/dev/null 2>&1 || return 0
    if ! node --input-type=module --check < "$file" >/dev/null 2>&1; then
        die "JavaScript syntax check failed for $file"
    fi
}

# patch_copy SRC DEST: write a patched copy of SRC to DEST, verify it.
patch_copy() {
    local src="$1" dest="$2" count
    file_has_target "$src" || die "expected line not found in $src (dock code changed upstream?)"
    count=$(grep -Fc -- "$TARGET" "$src" || true)
    [[ "$count" -eq 1 ]] || die "expected exactly 1 target line in $src, found $count"
    cp -- "$src" "$dest"
    TARGET="$TARGET" FIXED="$FIXED" perl -0777 -pi -e \
        's/\Q$ENV{TARGET}\E/$ENV{FIXED}/' -- "$dest"
    file_has_fix "$dest" || die "patch verification failed for $dest"
    syntax_check "$dest"
}

write_user_marker() {
    local src_ver src_md5
    src_ver=$(dock_version "$SYS_DIR")
    src_md5=$(md5sum -- "$SYS_FILE" | cut -d' ' -f1)
    {
        printf 'source_version=%s\n' "${src_ver:-unknown}"
        printf 'source_md5=%s\n' "$src_md5"
        printf 'applied_at=%s\n' "$(date -Iseconds)"
    } > "$USER_MARKER"
}

apply_system() {
    [[ -f "$SYS_FILE" ]] || die "Ubuntu Dock not found at $SYS_DIR"
    if file_has_fix "$SYS_FILE"; then
        note "system dock is already patched (v$(dock_version "$SYS_DIR"))"
        note "if the running session still glitches, log out and back in"
        return 0
    fi
    file_has_target "$SYS_FILE" || die "target line not found in $SYS_FILE (dock code changed upstream?)"
    command -v sudo >/dev/null 2>&1 || die "sudo not found; run with --user instead"
    command -v perl >/dev/null 2>&1 || die "perl is required"

    if [[ "${XDG_SESSION_TYPE:-}" == "x11" ]]; then
        note "note: this is a Wayland direct-scanout bug; on X11 the patch is harmless but unnecessary"
    fi

    mkdir -p -- "$STATE_DIR"
    # Always refresh the backup: after a package update the old backup no
    # longer matches the file we are about to patch.
    local tmpbak
    tmpbak=$(mktemp)
    sudo cat -- "$SYS_FILE" > "$tmpbak" || die "failed to read $SYS_FILE"
    [[ -s "$tmpbak" ]] || die "failed to back up $SYS_FILE"
    mv -- "$tmpbak" "$SYS_BAK"
    chmod 600 -- "$SYS_BAK"
    note "backup saved: $SYS_BAK"

    local tmp want got
    tmp=$(mktemp)
    patch_copy "$SYS_FILE" "$tmp"
    want=$(md5sum -- "$tmp" | cut -d' ' -f1)
    sudo install -m 0644 -o root -g root -- "$tmp" "$SYS_FILE"
    rm -f -- "$tmp"
    got=$(md5sum -- "$SYS_FILE" | cut -d' ' -f1)
    [[ "$want" == "$got" ]] || die "installed file does not match the patched copy"
    printf '%s\n' "$want" > "$SYS_MD5"
    note "patched: $SYS_FILE (dock v$(dock_version "$SYS_DIR"))"
    note "log out and back in to load it"
}

undo_system() {
    [[ -f "$SYS_FILE" ]] || { note "system dock not found"; return 0; }
    if ! file_has_fix "$SYS_FILE"; then
        note "system dock is not patched (a package update may have replaced it)"
        rm -f -- "$SYS_BAK" "$SYS_MD5"
        return 0
    fi
    [[ -f "$SYS_BAK" ]] || die "system dock is patched but the backup is missing ($SYS_BAK)"
    if [[ -f "$SYS_MD5" ]]; then
        local want cur
        want=$(cat -- "$SYS_MD5")
        cur=$(md5sum -- "$SYS_FILE" | cut -d' ' -f1)
        if [[ "$want" != "$cur" ]]; then
            note "system dock changed since it was patched (package update?);"
            note "not restoring the old backup. Reinstall the package if you want a pristine file."
            rm -f -- "$SYS_BAK" "$SYS_MD5"
            return 0
        fi
    fi
    sudo install -m 0644 -o root -g root -- "$SYS_BAK" "$SYS_FILE"
    rm -f -- "$SYS_BAK" "$SYS_MD5"
    note "restored the packaged dock; log out and back in"
}

apply_user() {
    [[ -f "$SYS_FILE" ]] || die "Ubuntu Dock not found at $SYS_DIR"
    command -v perl >/dev/null 2>&1 || die "perl is required"

    if [[ "${XDG_SESSION_TYPE:-}" == "x11" ]]; then
        note "note: this is a Wayland direct-scanout bug; on X11 the patch is harmless but unnecessary"
    fi

    if [[ -d "$USER_DIR" ]]; then
        if [[ -f "$USER_MARKER" ]]; then
            if file_has_fix "$USER_DIR/docking.js"; then
                note "user copy is already patched: $USER_DIR"
                return 0
            fi
            local tmp
            tmp=$(mktemp)
            patch_copy "$USER_DIR/docking.js" "$tmp"
            mv -- "$tmp" "$USER_DIR/docking.js"
            write_user_marker
            note "re-patched: $USER_DIR/docking.js"
            note "log out and back in to load it"
            return 0
        fi
        if file_has_fix "$USER_DIR/docking.js"; then
            note "found an existing patched user copy; adopting it"
            write_user_marker
            return 0
        fi
        die "$USER_DIR exists but was not created by this script; remove it or run 'undo --user --force' and retry"
    fi

    mkdir -p -- "$(dirname -- "$USER_DIR")"
    cp -a -- "$SYS_DIR" "$USER_DIR"
    local tmp
    tmp=$(mktemp)
    patch_copy "$USER_DIR/docking.js" "$tmp"
    mv -- "$tmp" "$USER_DIR/docking.js"
    write_user_marker
    note "created and patched: $USER_DIR (dock v$(dock_version "$SYS_DIR"))"
    note "log out and back in to load it"
    if ! user_extensions_allowed; then
        note "warning: allow-extension-installation is false, so GNOME will ignore the user copy"
    fi
}

undo_user() {
    [[ -d "$USER_DIR" ]] || { note "no user-space copy"; return 0; }
    if [[ ! -f "$USER_MARKER" && "${FORCE:-0}" -ne 1 ]]; then
        die "$USER_DIR was not created by this script; use --force to remove it"
    fi
    rm -rf -- "$USER_DIR"
    note "removed $USER_DIR; log out and back in"
}

status() {
    local sys_ver user_ver eff
    sys_ver=$(dock_version "$SYS_DIR")

    note "Ubuntu Dock ($UUID)"
    if [[ -f "$SYS_FILE" ]]; then
        if file_has_fix "$SYS_FILE"; then
            note "  system : $SYS_DIR - patched (v${sys_ver:-?})"
        else
            note "  system : $SYS_DIR - not patched (v${sys_ver:-?})"
        fi
    else
        note "  system : not found at $SYS_DIR"
    fi

    if [[ -d "$USER_DIR" ]]; then
        user_ver=$(dock_version "$USER_DIR")
        if file_has_fix "$USER_DIR/docking.js"; then
            note "  user   : $USER_DIR - patched (v${user_ver:-?})"
        else
            note "  user   : $USER_DIR - not patched (v${user_ver:-?})"
        fi
        if [[ -f "$USER_MARKER" ]]; then
            local src_ver src_md5 cur_md5
            src_ver=$(sed -n 's/^source_version=//p' "$USER_MARKER" | head -n1)
            src_md5=$(sed -n 's/^source_md5=//p' "$USER_MARKER" | head -n1)
            cur_md5=$(md5sum -- "$SYS_FILE" 2>/dev/null | cut -d' ' -f1)
            note "           created by this script from system v${src_ver:-?}"
            if [[ -n "$src_md5" && -n "$cur_md5" && "$src_md5" != "$cur_md5" ]]; then
                note "           warning: the system dock changed since this copy was made"
                note "           refresh with: $0 undo --user && $0 apply"
            fi
        fi
        if ! user_extensions_allowed; then
            note "           warning: allow-extension-installation=false, GNOME ignores the copy"
        fi
    else
        note "  user   : none"
    fi

    eff=$(effective_file)
    note "  loaded : $eff"
    if file_has_fix "$eff"; then
        note "  fix    : ACTIVE (log out/in if you just applied it)"
    else
        note "  fix    : NOT ACTIVE"
    fi

    note "  session: ${XDG_SESSION_TYPE:-unknown}${WAYLAND_DISPLAY:+ (Wayland)}"
    note "  dock   : position=$(gsettings get org.gnome.shell.extensions.dash-to-dock dock-position 2>/dev/null || echo '?') autohide=$(gsettings get org.gnome.shell.extensions.dash-to-dock autohide 2>/dev/null || echo '?') intellihide=$(gsettings get org.gnome.shell.extensions.dash-to-dock intellihide 2>/dev/null || echo '?')"
}

check() {
    local file
    case "${MODE:-}" in
        system) file="$SYS_FILE" ;;
        user)   file="$USER_DIR/docking.js" ;;
        *)      file=$(effective_file) ;;
    esac
    if [[ -f "$file" ]] && file_has_fix "$file"; then
        note "fix present: $file"
        return 0
    fi
    note "fix NOT present: $file"
    return 1
}

ACTION="apply"
MODE=""
FORCE=0

while (($#)); do
    case "$1" in
        apply|status|check|undo) ACTION="$1" ;;
        --system) MODE="system" ;;
        --user) MODE="user" ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
    shift
done

if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    die "run this script as your normal user, without sudo: it calls sudo itself and keeps its backup in your home"
fi

case "$ACTION" in
    apply)
        case "$MODE" in
            user) apply_user ;;
            *)    apply_system ;;
        esac
        ;;
    undo)
        case "$MODE" in
            user)   undo_user ;;
            system) undo_system ;;
            *)      undo_user; undo_system ;;
        esac
        ;;
    status) status ;;
    check)  check ;;
esac
