#!/usr/bin/env bash
# Applica la patch RTD3 al driver NVIDIA 615.71.09 e lo installa via DKMS.
# La correzione per dmem/kernel 7.3 NON va applicata a mano: la applica già il pacchetto
# nvidia-dkms-615-open (patches/buildfix_kernel_7.3.patch, elencata in dkms.conf).
# See README fix #15.
# Uso: sudo scripts/apply-nvidia-rtd3.sh          # applica
#      sudo scripts/apply-nvidia-rtd3.sh --undo   # ripristina il modulo precompilato Ubuntu
set -euo pipefail

VER=615.71.09
PKG=nvidia-dkms-615-open
SRC=/usr/src/nvidia-$VER
USER_HOME=$(getent passwd "${SUDO_USER:-$USER}" | cut -d: -f6)
RTD3="$(dirname "$(readlink -f "$0")")/nvidia-rtd3-kernel-7.3.patch"
DMEM_OLD="$USER_HOME/nvidia-dmem-7.3.patch"     # vecchia patch: va TOLTA se presente
MOK=/var/lib/shim-signed/mok/MOK.der

die() { echo "ERRORE: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "esegui con sudo."
[[ -d $SRC ]] || die "manca $SRC (nvidia-kernel-source-615-open)."
[[ -f $RTD3 ]] || die "manca $RTD3"

is_applied() { [[ -f $1 ]] && patch -d "$SRC" -p1 -R --dry-run -s -f < "$1" >/dev/null 2>&1; }

if [[ "${1:-}" == "--undo" ]]; then
    echo "== Rimuovo $PKG"
    apt remove -y "$PKG" || true
    echo "== Tolgo le patch dal sorgente"
    for p in "$DMEM_OLD" "$RTD3"; do
        if is_applied "$p"; then patch -d "$SRC" -p1 -R < "$p"; fi
    done
    echo "Fatto. Riavvia: torna il modulo precompilato di Ubuntu."
    exit 0
fi

echo "== 0. Controlli preliminari"
command -v dkms >/dev/null || die "dkms non installato: sudo apt install dkms"
apt-cache show "$PKG" >/dev/null 2>&1 || die "$PKG non trovato nei repo: esegui prima sudo apt update"
DEB=$(ls /var/cache/apt/archives/${PKG}_${VER}-*.deb 2>/dev/null | head -1 || true)
if [[ -z $DEB ]]; then
    (cd /var/cache/apt/archives && apt-get download "$PKG" >/dev/null) || die "non riesco a scaricare $PKG"
    DEB=$(ls /var/cache/apt/archives/${PKG}_${VER}-*.deb 2>/dev/null | head -1 || true)
fi
[[ -n $DEB ]] || die "non trovo il .deb di $PKG"

echo "== 1. Sorgente: tolgo la vecchia patch dmem (se presente), applico solo RTD3"
if is_applied "$DMEM_OLD"; then
    patch -d "$SRC" -p1 -R < "$DMEM_OLD"
fi
if is_applied "$RTD3"; then
    echo "   RTD3 già applicata."
else
    patch -d "$SRC" -p1 --dry-run -s < "$RTD3" || die "la patch RTD3 non si applica. Niente modificato."
    patch -d "$SRC" -p1 < "$RTD3"
fi

echo "== 2. Simulo cosa farà DKMS (patch Ubuntu del pacchetto) su una copia del sorgente"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
dpkg-deb -x "$DEB" "$TMP/deb"
cp -r "$SRC" "$TMP/src"
cp -r "$TMP/deb/usr/src/nvidia-$VER/." "$TMP/src/"
for p in $(sed -n 's/^PATCH\[1\]="\(.*\)"/\1/p' "$TMP/src/dkms.conf"); do
    patch -d "$TMP/src" -p1 --dry-run -s < "$TMP/src/patches/$p" \
        || die "la patch Ubuntu $p non si applicherebbe: DKMS fallirebbe. Mi fermo prima di apt."
    echo "   ok: $p"
done

echo "== 3. Installo $PKG (compila per tutti i kernel con header)"
apt install -y "$PKG"
dpkg-query -W -f='${Status}' "$PKG" 2>/dev/null | grep -q "install ok installed" \
    || die "$PKG non risulta installato correttamente. Per pulire: sudo ~/apply-nvidia-rtd3.sh --undo"

echo "== Stato DKMS"
dkms status nvidia
dkms status nvidia | grep -q "7.3.0-11-generic.*installed" \
    || die "modulo per 7.3.0-11 non installato. Log: /var/lib/dkms/nvidia/$VER/build/make.log"

echo "== 4. Secure Boot / chiave MOK"
if [[ ! -f $MOK ]]; then
    echo "ATTENZIONE: $MOK non esiste, i moduli potrebbero non essere firmati." >&2
elif mokutil --test-key "$MOK" 2>/dev/null | grep -q "already enrolled"; then
    echo "   chiave già registrata."
elif mokutil --list-new 2>/dev/null | grep -q "Certificate"; then
    echo "   registrazione già in coda. Al riavvio: MokManager → Enroll MOK."
else
    echo "   Registro la chiave: scegli una password temporanea (la richiede MokManager al riavvio)."
    mokutil --import "$MOK"
    echo "   Al riavvio: schermata blu MokManager → Enroll MOK → Continue → Yes → password → Reboot."
fi

cat <<'EOF'

== Fatto. Ora riavvia, poi verifica:
  uname -r                                                    # atteso: 7.3.0-11-generic
  modinfo -n nvidia                                           # atteso: modulo installato da DKMS
  grep "Runtime D3" /proc/driver/nvidia/gpus/*/power          # atteso: Enabled (fine-grained)
  cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status  # atteso: suspended (dopo qualche secondo)

Se qualcosa va storto: sudo ~/apply-nvidia-rtd3.sh --undo   e riavvia.
EOF
