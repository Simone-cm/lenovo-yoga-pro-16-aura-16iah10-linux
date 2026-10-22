#!/bin/bash
# systemd-sleep hook: workaround for intel_quickspi (Intel THC) aborting suspend
# on this machine (Yoga Pro 16 IAH10, kernel 7.3.0-9-generic).
#
# quickspi_suspend() sends SET_POWER to the touch controller and times out
# (TXN/DMA errors), which aborts the whole system suspend:
#   intel_quickspi 0000:00:10.0: Write SET_POWER command failed, ret = -110
#   PM: pci_pm_suspend(): quickspi_suspend [intel_quickspi] returns -110
#   systemd-sleep: Failed to put system to sleep... Connection timed out
#
# logind then keeps retrying every ~30s while the lid stays closed, so the
# machine never sleeps and the battery drains. The repeated failed suspend
# cycles can also leave the controller wedged (touchscreen dead until the
# PCI device is unbound/rebound or the machine reboots).
#
# Unbind the THC PCI device before sleeping and rebind it on resume; the
# touchscreen and pen are re-probed through the normal PCI path. The touchpad
# is on I2C (SYNA2BA6:00) and is not affected.
#
# Install as /usr/lib/systemd/system-sleep/quickspi-thc.sh (root:root, 0755).

THC_PCI="0000:00:10.0"
DRV=/sys/bus/pci/drivers/intel_quickspi
DEV=/sys/bus/pci/devices/$THC_PCI

log() { logger -t quickspi-thc-sleep "$*"; }

case "$1" in
    pre)
        if [ -e "$DRV/$THC_PCI" ]; then
            log "unbinding $THC_PCI before $2"
            echo "$THC_PCI" > "$DRV/unbind" || log "unbind failed"
        fi
        ;;
    post)
        # wait for the device to be present again, then rebind it
        for _ in $(seq 1 50); do
            [ -e "$DEV" ] && break
            sleep 0.1
        done
        if [ -e "$DEV" ] && [ ! -e "$DRV/$THC_PCI" ]; then
            log "rebinding $THC_PCI after $2"
            echo "$THC_PCI" > "$DRV/bind" || log "rebind failed"
        fi
        ;;
esac

exit 0
