#!/usr/bin/env bash
# Apply the RTD3 patch to the NVIDIA 620 driver and build it via DKMS.
# The dmem/kernel 7.3 build fix is no longer needed: 620 already handles the new
# dmem_cgroup_register_region() prototype (NV_DMEM_CGROUP_REGISTER_REGION_HAS_INIT_ARG).
# See README fix #15.
#
# The driver version is auto-detected from the installed 620-open packages
# (e.g. 620.73.04 today, 620.85.02 once Ubuntu packages it), so a plain
# "apt full-upgrade" is all that is needed before re-running this script.
# 620.85.02+: NVIDIA removed the sysfs_config_file mechanism that broke RTD3
# on kernel 7.3, so the local patch is skipped (upstream_fixed below) and the
# Ubuntu prebuilt module should work as-is.
#
# Works both from the prebuilt Ubuntu driver and after an "apt upgrade" that has
# already installed nvidia-dkms-620-open: in that case it force-rebuilds the
# module (a plain apt install is a no-op, and the postinst skips modules that
# are already "built"/"installed").
#
# Usage: sudo scripts/apply-nvidia-rtd3.sh          # apply / refresh
#        sudo scripts/apply-nvidia-rtd3.sh --check  # status only, changes nothing
#        sudo scripts/apply-nvidia-rtd3.sh --undo   # restore the prebuilt module
set -euo pipefail

PKG=nvidia-dkms-620-open
SRC_PKG=nvidia-kernel-source-620-open
HERE=$(dirname "$(readlink -f "$0")")
# Local patch, regenerated against 620.73.04. Only applied to versions that
# still have the sysfs_config_file mechanism (i.e. < 620.85.02, see below).
RTD3="$HERE/nvidia-rtd3-kernel-7.3-620.patch"
MOK=/var/lib/shim-signed/mok/MOK.der

die() { echo "ERROR: $*" >&2; exit 1; }

# Simulation temp dir: global, so the EXIT trap can still remove it after the
# function returns (a `local` there caused "tmp: unbound variable" on exit
# under set -u).
SIM_TMP=""
cleanup_tmp() {
    if [[ -n ${SIM_TMP:-} ]]; then
        rm -rf "$SIM_TMP"
        SIM_TMP=""
    fi
}

# On Ctrl+C also terminate child processes (dkms/make), otherwise they are
# left behind as orphans.
kill_tree() {
    local pid=$1 child
    for child in $(pgrep -P "$pid" 2>/dev/null); do
        kill_tree "$child"
    done
    kill -TERM "$pid" 2>/dev/null || true
}
on_interrupt() {
    local child
    trap - INT TERM
    echo >&2
    echo "Interrupted: terminating child processes (dkms/make)..." >&2
    for child in $(pgrep -P $$ 2>/dev/null); do
        kill_tree "$child"
    done
    cleanup_tmp
    exit 130
}
trap cleanup_tmp EXIT
trap on_interrupt INT TERM

pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q "install ok installed"; }

# Upstream version (620.85.02) from a Debian version (620.85.02-0ubuntu0.26.10.1)
upstream_ver() { local v=${1%%-*}; printf '%s' "${v#*:}"; }

# Driver version to patch/build: the installed 620-open packages win (they
# match /usr/src after an apt upgrade), then the newest source tree on disk,
# then the APT candidate. Fallback keeps --check usable on a bare system.
detect_ver() {
    local p v d
    for p in "$PKG" "$SRC_PKG"; do
        v=$(dpkg-query -W -f='${Version}' "$p" 2>/dev/null || true)
        if [[ -n $v && $v != "(none)" ]]; then
            upstream_ver "$v"; return 0
        fi
    done
    d=$(ls -d /usr/src/nvidia-620.* 2>/dev/null | sort -V | tail -n 1 || true)
    if [[ -n $d ]]; then
        basename "$d" | sed 's/^nvidia-//'; return 0
    fi
    v=$(apt-cache policy "$SRC_PKG" 2>/dev/null | awk '/Candidate:/{print $2; exit}' || true)
    if [[ -n $v && $v != "(none)" ]]; then
        upstream_ver "$v"; return 0
    fi
    printf '%s' "620.73.04"
}

VER=$(detect_ver)
SRC=/usr/src/nvidia-$VER

# Installed kernels with headers (DKMS can only build for those)
kernels() {
    local d
    for d in /lib/modules/*/build; do
        [[ -d $d ]] || continue
        basename "$(dirname "$d")"
    done
}

has_fix() { [[ -f $SRC/nvidia/nv-pci.c ]] && grep -q 'scoped_with_init_fs' "$SRC/nvidia/nv-pci.c"; }

# 620.85.02+: NVIDIA removed the sysfs_config_file mechanism altogether
# (nv_get_pci_sysfs_config()/filp_open() gone from nv-pci.c, the file handle
# gone from nv-linux.h, and nv_dynamic_power_available() in nv.c no longer
# gated on it), so RTD3 works unpatched on kernel 7.3. Detected by the
# absence of that mechanism; the local patch is then skipped.
upstream_fixed() {
    [[ -f $SRC/nvidia/nv-pci.c ]] || return 1
    ! grep -q 'nv_get_pci_sysfs_config' "$SRC/nvidia/nv-pci.c" \
        && ! grep -q 'sysfs_config_file' "$SRC/nvidia/nv-pci.c" \
        && { [[ ! -f $SRC/common/inc/nv-linux.h ]] || ! grep -q 'sysfs_config_file' "$SRC/common/inc/nv-linux.h"; }
}

patch_applied() { [[ -f $RTD3 ]] && patch -d "$SRC" -p1 -R --dry-run -s -f < "$RTD3" >/dev/null 2>&1; }

status() {
    local p mod
    echo "== Driver version:       $VER (auto-detected)"
    if [[ -d $SRC ]]; then
        echo "== Source:               $SRC present"
        if has_fix; then
            echo "== RTD3 patch in source: yes (local patch)"
        elif upstream_fixed; then
            echo "== RTD3 patch in source: not needed (upstream fix in $VER)"
        else
            echo "== RTD3 patch in source: no"
        fi
    else
        echo "== Source:               $SRC MISSING"
    fi
    if pkg_installed "$PKG"; then
        echo "== Package:              $PKG installed"
    else
        echo "== Package:              $PKG missing"
    fi
    echo "== DKMS:"
    if command -v dkms >/dev/null; then dkms status nvidia || true; else echo "   dkms not installed"; fi
    for mod in $(kernels 2>/dev/null); do
        echo "   $mod -> $(modinfo -n -k "$mod" nvidia 2>/dev/null || echo 'no module')"
    done
    echo "== Runtime D3:"
    for p in /proc/driver/nvidia/gpus/*/power; do
        [[ -f $p ]] || continue
        grep "Runtime D3" "$p" || true
    done
    if [[ -f /sys/bus/pci/devices/0000:01:00.0/power/runtime_status ]]; then
        echo "== PCI runtime_status:   $(cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status)"
    fi
}

# Check that the Ubuntu patches listed in dkms.conf actually apply, skipping
# those guarded by PATCH_MATCH for kernels they do not target. This avoids
# leaving dpkg half-configured if the DKMS build fails.
simulate_ubuntu_patches() {
    local deb dk i p match k
    SIM_TMP=$(mktemp -d)
    deb=$(ls /var/cache/apt/archives/${PKG}_${VER}-*.deb 2>/dev/null | head -1 || true)
    if [[ -z $deb ]]; then
        mkdir -p "$SIM_TMP/dl"
        ( cd "$SIM_TMP/dl" && apt-get download "$PKG" >/dev/null 2>&1 ) \
            || die "cannot download $PKG (run apt update?)"
        deb=$(ls "$SIM_TMP/dl"/${PKG}_${VER}-*.deb 2>/dev/null | head -1 || true)
        if [[ -z $deb ]]; then
            other=$(ls "$SIM_TMP/dl"/${PKG}_*.deb 2>/dev/null | head -1 || true)
            [[ -z $other ]] || die "APT candidate $(basename "$other") does not match detected driver $VER: run 'sudo apt full-upgrade' first, then re-run this script."
            die "cannot find the $PKG $VER .deb"
        fi
    fi
    [[ -n $deb ]] || die "cannot find the $PKG $VER .deb"

    dpkg-deb -x "$deb" "$SIM_TMP/deb"
    dk="$SIM_TMP/deb/usr/src/nvidia-$VER/dkms.conf"
    [[ -f $dk ]] || die "dkms.conf missing in $PKG"

    for k in $(kernels); do
        for i in $(sed -n 's/^PATCH\[\([0-9]\+\)\]=.*/\1/p' "$dk"); do
            p=$(sed -n "s/^PATCH\[$i\]=\"\(.*\)\"/\1/p" "$dk")
            [[ -n $p ]] || continue
            match=$(sed -n "s/^PATCH_MATCH\[$i\]=['\"]\(.*\)['\"]/\1/p" "$dk")
            if [[ -n $match ]] && ! [[ $k =~ $match ]]; then
                echo "   skipping $p for $k (PATCH_MATCH not satisfied)"
                continue
            fi
            rm -rf "$SIM_TMP/src"
            cp -r "$SRC" "$SIM_TMP/src"
            cp -r "$SIM_TMP/deb/usr/src/nvidia-$VER/." "$SIM_TMP/src/"
            patch -d "$SIM_TMP/src" -p1 --dry-run -s < "$SIM_TMP/src/patches/$p" \
                || die "Ubuntu patch $p would not apply to $k: DKMS would fail. Stopping before touching the system."
            echo "   ok: $p ($k)"
        done
    done
}

[[ $EUID -eq 0 ]] || die "run with sudo."

case "${1:-}" in
    --check|status)
        status
        exit 0
        ;;
    --undo)
        if pkg_installed "$PKG"; then
            echo "== Removing $PKG"
            apt remove -y "$PKG"
        fi
        if [[ -d $SRC ]]; then
            if patch_applied; then
                echo "== Reverting the RTD3 patch in the source tree"
                patch -d "$SRC" -p1 -R < "$RTD3"
            elif upstream_fixed; then
                echo "== Source $VER already contains the upstream fix: nothing to revert"
            elif has_fix; then
                die "the source contains scoped_with_init_fs() but the patch is not reversible: check $SRC/nvidia/nv-pci.c"
            fi
        fi
        echo "Done. Reboot: the prebuilt Ubuntu module is back (GPU works, RTD3 stays off)."
        exit 0
        ;;
    "") ;;
    *) die "usage: $0 [--check|--undo]" ;;
esac

echo "== 0. Preflight checks"
command -v dkms >/dev/null || die "dkms is not installed: sudo apt install dkms"
[[ -f $RTD3 ]] || die "$RTD3 is missing"

if [[ ! -d $SRC ]]; then
    echo "   source tree missing: installing $SRC_PKG (does not build anything)"
    apt install -y "$SRC_PKG"
    # apt may have installed a newer source than the version detected before
    detected=$(detect_ver)
    if [[ $detected != "$VER" ]]; then
        echo "   detected version updated: $VER -> $detected"
        VER=$detected
        SRC=/usr/src/nvidia-$VER
    fi
fi
[[ -d $SRC ]] || die "$SRC is still missing after installing $SRC_PKG."

echo "== 1. RTD3 patch"
if has_fix; then
    echo "   already applied in $SRC/nvidia/nv-pci.c"
elif upstream_fixed; then
    echo "   not needed: upstream $VER already fixes RTD3 (sysfs_config_file mechanism removed)"
    echo "   (the Ubuntu prebuilt module should work as-is; '--undo' restores it)"
else
    patch -d "$SRC" -p1 --dry-run -s < "$RTD3" \
        || die "the RTD3 patch does not apply to $SRC. Nothing was modified."
    patch -d "$SRC" -p1 < "$RTD3"
fi
has_fix || upstream_fixed \
    || die "neither the local RTD3 patch nor the upstream fix is present in $SRC after this step."

echo "== 2. Dry-running the package's Ubuntu patches on a copy of the source"
simulate_ubuntu_patches

echo "== 3. DKMS build"
if pgrep -f "dkms (build|install) .* -v $VER" >/dev/null; then
    die "a DKMS process is already running for $VER (probably an interrupted run).
       Check with: pgrep -a -f 'dkms .*$VER'   and terminate it before retrying."
fi
if pkg_installed "$PKG"; then
    echo "   $PKG is already installed: rebuilding the module from the patched source"
    dkms remove -m nvidia -v "$VER" --all >/dev/null 2>&1 || true
    for k in $(kernels); do
        echo "   building for $k"
        dkms install --force -m nvidia -v "$VER" -k "$k"
    done
else
    echo "   installing $PKG (builds immediately for every kernel with headers)"
    apt install -y "$PKG"
fi

echo "== 4. Module check"
for k in $(kernels); do
    # `dkms status` can be transient (or say "installed" for the identical
    # prebuilt module): only the module the kernel will actually load counts.
    path=$(modinfo -n -k "$k" nvidia 2>/dev/null || true)
    [[ $path == /lib/modules/$k/updates/dkms/* ]] \
        || die "for $k the DKMS module does not take precedence (modinfo -n: ${path:-none}).
       Check: dkms status nvidia ; ls /lib/modules/$k/updates/dkms/"
    echo "   ok: $k -> $path"
done

echo "== 5. Secure Boot / MOK key"
if [[ ! -f $MOK ]]; then
    echo "WARNING: $MOK does not exist, modules may not be signed." >&2
else
    # mokutil --test-key exits 1 even when the key is enrolled, so do not let
    # `set -o pipefail` mask a successful match.
    mok_test=$(mokutil --test-key "$MOK" 2>&1 || true)
    mok_new=$(mokutil --list-new 2>&1 || true)
    if grep -q "already enrolled" <<<"$mok_test"; then
        echo "   key already enrolled."
    elif grep -q "Certificate" <<<"$mok_new"; then
        echo "   enrollment already pending. On reboot: MokManager → Enroll MOK."
    else
        echo "   Importing the key: choose a temporary password (MokManager asks for it on reboot)."
        mokutil --import "$MOK"
        echo "   On reboot: blue MokManager screen → Enroll MOK → Continue → Yes → password → Reboot."
    fi
fi

cat <<EOF

== Done. Now reboot, then verify:
  uname -r                                                    # expected: $(uname -r)
  modinfo -n nvidia                                           # expected: module built by DKMS
  grep "Runtime D3" /proc/driver/nvidia/gpus/*/power          # expected: Enabled (fine-grained)
  cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status  # expected: suspended

If something goes wrong: sudo $0 --undo   and reboot.
EOF
