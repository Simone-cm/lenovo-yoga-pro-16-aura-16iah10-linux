#!/usr/bin/env bash
# Fix Waydroid gralloc device on Intel+NVIDIA hybrid systems.
#
# Waydroid freezes gralloc.gbm.device into /var/lib/waydroid/waydroid_base.prop
# and the single bind-mounted render node into config_nodes at `waydroid init`
# time. But /dev/dri/renderD numbering is assigned by driver registration order
# at boot (race between xe and nvidia-drm), so a hardcoded renderDxxx can flip
# from Intel to NVIDIA between boots. Then GBM buffers are allocated on NVIDIA
# while EGL/Vulkan use Mesa/Intel -> surfaceflinger aborts:
# "output buffer not gpu writeable" (crash loop).
#
# This script mirrors upstream tools/helpers/gpu.py: pick the first
# /dev/dri/renderD* whose kernel driver is NOT "nvidia".
#
# Usage:
#   sudo /usr/local/bin/waydroid-gpu-fix.sh          # apply fix
#   DRY_RUN=1 ~/fix-waydroid-gpu.sh                  # only print, no write
set -euo pipefail

PROP="/var/lib/waydroid/waydroid_base.prop"
# Second frozen location: LXC config that bind-mounts ONLY ONE render node
# into the container. If this still points at the NVIDIA node, Android never
# even sees the Intel node named in waydroid_base.prop.
NODES="/var/lib/waydroid/lxc/waydroid/config_nodes"

# Wait (max ~10s) for DRM render nodes to appear (useful at boot)
for _ in $(seq 1 20); do
    ls /dev/dri/renderD* >/dev/null 2>&1 && break
    sleep 0.5
done

TARGET=""
for node in $(ls /dev/dri/renderD* 2>/dev/null | sort); do
    dev="$(basename "$node")"
    driver="$(grep '^DRIVER=' "/sys/class/drm/$dev/device/uevent" 2>/dev/null | cut -d= -f2 || true)"
    echo "detected: $node driver=$driver"
    if [ "$driver" != "nvidia" ] && [ -n "$driver" ]; then
        TARGET="$node"
        break
    fi
done

if [ -z "$TARGET" ]; then
    echo "ERROR: no non-nvidia render node found" >&2
    exit 1
fi

echo "selected gralloc device: $TARGET"
echo "current in $PROP: $(grep '^gralloc.gbm.device=' "$PROP" || echo '(none)')"
echo "current in $NODES: $(grep '/dev/dri/renderD' "$NODES" || echo '(none)')"

if [ "${DRY_RUN:-0}" = "1" ]; then
    echo "DRY_RUN=1: would set gralloc.gbm.device=$TARGET in $PROP"
    echo "DRY_RUN=1: would rewrite /dev/dri/renderD* entries to $TARGET in $NODES"
    exit 0
fi

# Require root for the actual write
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: must run with sudo/root to edit $PROP and $NODES" >&2
    exit 1
fi

sed -i "s|^gralloc.gbm.device=.*|gralloc.gbm.device=$TARGET|" "$PROP"
# config_nodes line is: lxc.mount.entry = /dev/dri/renderD129 dev/dri/renderD129 ...
# The destination token has NO leading slash, so match the renderD basename
# (not "/dev/dri/renderD...") to rewrite BOTH source and destination to the
# same node name; a src!=dst mismatch is confusing and fragile.
sed -i "s|renderD[0-9]\+|$(basename "$TARGET")|g" "$NODES"
echo "updated $PROP: $(grep '^gralloc.gbm.device=' "$PROP")"
echo "updated $NODES: $(grep '/dev/dri/renderD' "$NODES")"
