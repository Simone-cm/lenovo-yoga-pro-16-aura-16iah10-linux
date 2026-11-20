#!/usr/bin/env bash
# Impedisce a mutter/gnome-shell di aprire la GPU NVIDIA (mutter issue #2969),
# così la dGPU può andare in runtime suspend. See README fix #15.
# Uso: sudo ./fix-nvidia-idle.sh [--undo]
set -euo pipefail

RULE=/etc/udev/rules.d/61-mutter-ignore-nvidia.rules

[[ $EUID -eq 0 ]] || { echo "Esegui con sudo." >&2; exit 1; }

if [[ "${1:-}" == "--undo" ]]; then
    rm -f "$RULE"
    udevadm control --reload
    echo "Regola rimossa. Riavvia per ripristinare."
    exit 0
fi

# Trova la GPU NVIDIA con output DRM (vendor 0x10de, classe display 0x03xxxx)
PCI=""
for d in /sys/bus/pci/devices/*; do
    if [[ $(cat "$d/vendor") == 0x10de && $(cat "$d/class") == 0x03* ]]; then
        PCI=$(basename "$d"); break
    fi
done
[[ -n "$PCI" ]] || { echo "Nessuna GPU NVIDIA trovata." >&2; exit 1; }

# Avvisa se ci sono monitor connessi alla NVIDIA (smetterebbero di funzionare)
for c in /sys/bus/pci/devices/$PCI/drm/card*/card*-*; do
    [[ -e "$c/status" && $(cat "$c/status") == connected ]] && \
        echo "ATTENZIONE: $(basename "$c") è connesso alla NVIDIA e verrà ignorato da GNOME."
done

cat > "$RULE" <<EOF
# Generato da ~/fix-nvidia-idle.sh — see README fix #15
SUBSYSTEM=="drm", KERNEL=="card*", KERNELS=="$PCI", TAG+="mutter-device-ignore"
EOF
udevadm control --reload

echo "Regola scritta in $RULE per $PCI."
echo "Riavvia il PC, poi verifica:"
echo "  nvidia-smi                                   # gnome-shell non deve comparire"
echo "  cat /sys/bus/pci/devices/$PCI/power/runtime_status   # atteso: suspended"
