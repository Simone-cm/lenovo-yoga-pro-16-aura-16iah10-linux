# Lenovo Yoga Pro 16 Aura Edition (16IAH10) — Ubuntu Linux notes

Model: Lenovo Yoga Pro 16 Aura Edition, 16IAH10 (DMI product `83L0`)
GPU: Intel Arrow Lake-P (Arc Pro 130T/140T, integrated) + NVIDIA GeForce RTX 5060 Max-Q (discrete, hybrid graphics)
OS: Ubuntu 26.10 (Stonking), kernel `7.3.0-11-generic` (notes originally written on 26.04)

This repo collects what works/doesn't work and the fixes applied to run Ubuntu well on this laptop.

## Component status

| Component | Status | Notes |
|---|---|---|
| Internal display (panel) | ✅ Working | — |
| VRR (panel, Variable Refresh Rate) | 🟡 Works, not recommended | ⚠️ Causes performance issues — keep it off, see fix #16. ⚠️ Known GNOME/Mutter bug: after resume from sleep, setting brightness stops working at all (not just the hotkeys — the Settings/Quick Settings slider is affected too) because GNOME selects the wrong backlight device — workaround in fix #5 |
| Touchpad (Synaptics `SYNA2BA6:00`) | ✅ Working | ⚠️ Middle-click needs the `gsettings` fix in #3, otherwise misbehaves |
| Keyboard | ✅ Working | — |
| Trackpad scroll speed (Wayland) | ✅ Working | Needs the **Wayland Scroll Factor** app, see fix #4 — no native GNOME control |
| Webcam (Bison Electronics, RGB) | ✅ Working | `/dev/video0`/`video1` |
| IR camera (Windows Hello-style) | ✅ Working | No pre-built Howdy package for Ubuntu 26.04 (`resolute`) yet — built from source and working, see fix #8. `/dev/video2`/`video3` |
| Intel Arrow Lake-P iGPU | ✅ Working | Runs on `xe` driver (fix #1) — not required, but smoother and `i915` is being phased out |
| NVIDIA RTX 5060 Max-Q (dGPU) | ✅ Working | ⚠️ Use driver **610-open or newer** for correct gaming performance — running **620-open (620.73.04)**, see fix #1b |
| Hybrid graphics switching | ✅ Working | — |
| Waydroid | ✅ Working (with fix) | ⚠️ On this hybrid Intel+NVIDIA machine it crash-loops whenever the `/dev/dri/renderD*` numbering flips between boots (Intel `xe` vs `nvidia-drm` registration race) — keep both frozen GPU references in sync with `scripts/fix-waydroid-gpu.sh`, see fix #18 |
| dGPU runtime power-off (RTD3) | ✅ Working (patched DKMS) | ⚠️ Broken on kernel 7.3 with both 615 and Ubuntu's 620.73.04 (`Runtime D3 status: Not supported`, ~4–8 W wasted at idle) — fixed by a one-file driver patch built via DKMS, see fix #15 (upstream 620.85.02 fixes it too but is not packaged by Ubuntu yet, 2026-12-08). HDMI works (no udev ignore rule needed) |
| GPU performance (overall) | 🟡 Conditional | ⚠️ Requires the `performance` power profile — `balanced`/`power-saver` caps GPU usage, see fix #2 |
| Touchscreen / pen (Goodix `27C6:012D`, Intel THC) | 🟡 Conditional | ⚠️ The `intel_quickspi` driver aborts system suspend with `-110` and can leave the touchscreen dead until the PCI device is unbound/rebound — sleep hook in fix #14 |
| Suspend/resume (s2idle) | 🟡 Workaround | ⚠️ Was silently failing: `intel_quickspi` times out in `quickspi_suspend()` (`-110`), so logind retried every ~30s and never slept — THC unbound/rebound around sleep by the hook in fix #14. NVIDIA suspend/resume/hibernate units present; not yet stress-tested — see TODO |
| Occasional GPU hangs/freezes | 🟡 Rare, unresolved upstream | Tracked as [i915 kernel#14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469) — see fix #6. Uncertain whether it fully applies to Arrow Lake vs. the Meteor Lake hardware in that thread |
| Firefox (Snap build) | ❌ Broken | No Intel Arc hardware acceleration — replace with `.deb` build, see fix #7 |
| Flutter SDK | ✅ Working | Flutter 3.47.6 stable in ~/dev/flutter, see fix #9 |
| Wi-Fi / Bluetooth | ✅ Working | — |
| Battery / power management | ✅ Working | — |

## Fixes applied

### 1. Intel graphics driver: `i915` disabled in favor of `xe`

Not strictly required — Arrow Lake-P works with either driver — but `xe` gives a noticeably smoother experience (better power management, fewer glitches) and `i915` is the legacy driver being phased out across the board for newer Intel GPUs. Switching now avoids depending on a driver that's being deprecated.

Configured via kernel cmdline in `/etc/default/grub`:

```
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash i915.force_probe=!7d51 xe.force_probe=7d51"
```

This tells `i915` **not** to probe PCI ID `7d51` (Arrow Lake-P) and forces `xe` to probe it instead. After editing: `sudo update-grub` and reboot.

Verify it's active:
```
lsmod | grep -E '^xe |^i915'
cat /proc/cmdline
```

### 1b. NVIDIA driver: use at least version 610 (open kernel modules) — 620-open in use

Strongly recommended: install NVIDIA driver **610-open or newer** (currently running `nvidia-driver-620-open`, 620.73.04). Older driver versions have noticeably worse gaming performance on this GPU (RTX 5060 Max-Q, Blackwell architecture) — the open-kernel-module variant is now the recommended/default one for this GPU generation, not the legacy proprietary modules. `nvidia-driver-615-open` is now a **transitional package** that pulls in 620.

Check current version:
```
nvidia-smi --query-gpu=driver_version,name --format=csv
```
Install/upgrade:
```
sudo apt install nvidia-driver-620-open
```

By default the kernel module is **not compiled locally**: Ubuntu ships it prebuilt and signed (Secure Boot compatible) in `linux-modules-nvidia-620-open-<kernel>`, so there is no DKMS build step. **Exception:** on kernel 7.3 the prebuilt module can't power the dGPU off — the RTD3 fix in #15 switches to a patched DKMS build (module then lives in `/lib/modules/<kernel>/updates/dkms/`). Verify after a reboot with `nvidia-smi` (KMD and UMD versions should match) and `modinfo -n nvidia`:
- prebuilt: `/lib/modules/<kernel>/kernel/nvidia-620-open/nvidia.ko`
- patched DKMS build from #15: `/lib/modules/<kernel>/updates/dkms/nvidia.ko.zst`

To make GNOME render on the Intel iGPU while keeping the NVIDIA GPU available (offload with `prime-run <cmd>`):
```
sudo prime-select on-demand
```
If GNOME still picks the NVIDIA GPU as primary, force the Intel one with a udev rule (replace `card0` with the Intel `card` from `/sys/class/drm/card?`):
```
echo 'ENV{DEVNAME}=="/dev/dri/card0", TAG+="mutter-device-preferred-primary"' | sudo tee /etc/udev/rules.d/61-mutter-primary-gpu.rules
```

### 2. Performance mode required to use the full GPU

**If the power profile isn't set to `performance`, the GPU (especially the discrete NVIDIA one) isn't fully utilized.** With `balanced` or `power-saver` performance is clearly capped.

Check/set:
```
powerprofilesctl list
powerprofilesctl set performance
```

The chosen profile is also persisted at the GNOME session level (`last-selected-power-profile` in dconf) — already set to `performance` on this machine.

### 3. Touchpad middle-click fix

The actual working fix is a single `gsettings` command:
```
gsettings set org.gnome.desktop.peripherals.touchpad middle-click-emulation true
```
Setting `middle-click-emulation` to `true` fixes the unwanted middle-click behavior on this Synaptics touchpad (`SYNA2BA6:00 06CB:CFD3 Mouse`) — counterintuitive (the name suggests it *enables* emulation rather than fixing something), but it's the confirmed working command. Persists via dconf/gsettings, no extra package or service required.

Verify:
```
gsettings get org.gnome.desktop.peripherals.touchpad middle-click-emulation
```

(`input-remapper` was tried earlier as an alternative fix and has since been fully removed from the system — package purged, leftover config and broken systemd symlink cleaned up.)

### 4. Wayland Scroll Factor

Used to fix scroll speed/factor on Wayland (where GNOME doesn't expose a native slider for this): the **Wayland Scroll Factor** app (`io.github.danielgrasso.WaylandScrollFactor`), present among installed/favorite apps. Not managed via standard gsettings — it's a separate app acting as a translation layer for scroll events.

### 5. VRR toggle around sleep/resume (GNOME/Mutter bug workaround)

Known bug: after resuming from sleep, GNOME picks the wrong backlight device for this panel, so **setting brightness stops working entirely** — not just the keyboard hotkeys, the Settings/Quick Settings brightness slider is unresponsive too (similar underlying Mutter display re-detection issue as [mutter#4111](https://gitlab.gnome.org/GNOME/mutter/-/work_items/4111) and [mutter#3419](https://gitlab.gnome.org/GNOME/mutter/-/issues/3419)). The workaround is to force a full modeset (flip VRR ON→OFF or OFF→ON and restore) right after resume, which makes Mutter re-enumerate the outputs and pick the correct backlight again.

Files in this repo:
- `scripts/toggle-vrr.sh` — CLI: `toggle-vrr.sh on|off|kick`. Uses only `gdbus` + `perl` (no extra dependencies) to talk to `org.gnome.Mutter.DisplayConfig` over D-Bus. `kick` reads the current state, flips it, then restores it — forcing the modeset. It rebuilds the full monitor configuration from Mutter's current state every time, so any other connected monitor (e.g. an external display while docked) is preserved unchanged on its current mode — only the built-in panel's (`eDP-*`) mode gets the `+vrr` suffix added/removed. Safe to run docked or undocked.
- `scripts/vrr-sleep-hook.sh` — `systemd-sleep` hook, to be installed as `/lib/systemd/system-sleep/vrr-hook.sh` (root:root, 0755). On resume (`post`), waits 2s and calls `~/bin/toggle-vrr.sh kick` as user `simone`.

Install (note: the hook hardcodes `/home/simone/bin/toggle-vrr.sh`, so the CLI **must** live in `~/bin` — if it is missing the hook exits 1 and `systemd-suspend.service` is reported as failed):
```
mkdir -p ~/bin
cp scripts/toggle-vrr.sh ~/bin/toggle-vrr.sh
chmod 0755 ~/bin/toggle-vrr.sh
sudo cp scripts/vrr-sleep-hook.sh /lib/systemd/system-sleep/vrr-hook.sh
sudo chown root:root /lib/systemd/system-sleep/vrr-hook.sh
sudo chmod 0755 /lib/systemd/system-sleep/vrr-hook.sh
```

Test without actually suspending:
```
sudo /lib/systemd/system-sleep/vrr-hook.sh post suspend
```

### 6. Occasional freezes / GPU hangs — tracked upstream, likely PCODE/CSME firmware

Rare full-screen freezes happen occasionally (system stays alive — SSH still works, audio keeps playing — only the display output stops updating). Noticeably rarer here than on Windows on the same hardware, where similar reports describe it as much more frequent/critical.

Tracked upstream as [drm/i915 kernel issue #14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469), *"GPU Hang Intel Core Ultra 9 185H / Intel Arc Graphics (MTL)"* — open since June 2025, 48+ participants, still unresolved as of the latest comments (mid-2026). Typical `dmesg` signature right before the freeze:
```
i915 0000:00:02.0: [drm] *ERROR* GT0: GUC: TLB invalidation response timed out for seqno ...
i915 0000:00:02.0: [drm] GPU HANG: ecode 12:0:00000000
i915 0000:00:02.0: [drm] GT0: Resetting chip for stopped heartbeat on rcs0
```
(on the `xe` driver the equivalent line is `TLB invalidation fence timeout, seqno=... recv=...`).

**Note on applicability to this laptop**: the thread is specifically about the Meteor Lake (MTL) integrated GPU (PCI ID `8086:7d55`/`7d45`), reported on many different OEM laptops (Lenovo, Framework, ASUS, HP, Dell, ThinkPad, etc.) all sharing the same Intel Core Ultra 100-series/MTL silicon. This machine's GPU is Arrow Lake-P (PCI ID `7d51`, see fix #1) — a newer, different generation — and already runs on the `xe` driver by default rather than `i915`. It is not confirmed that this exact upstream bug applies to Arrow Lake; it's recorded here because the symptom (rare full freeze, system otherwise alive) matches and the underlying GuC/TLB-invalidation mechanism is shared across the two platforms.

Summary of the upstream investigation so far:
- Intel engineering (`@dceraolo`, GuC firmware team) traced it to the GuC (GPU microcontroller) losing communication with the driver during RC6 power-state wake-up, essentially a race condition — first suspected to need a **PCODE fix** (PCODE is bundled inside the platform's CSME/Intel ME firmware and shipped via BIOS updates).
- Multiple users confirm Intel's GuC team **saw the same symptom on Windows too, and it was fixed there by a PCODE update** — the working theory is the same PCODE fix should help on Linux once OEMs actually ship it.
- Results updating BIOS/CSME on Linux are **mixed and inconsistent**: several users on Lenovo (ThinkPad P1 Gen 7, Yoga 7 14IML9) and others report the hangs stopped for months after updating Intel ME/CSME to `18.1.18.2644` or newer (Lenovo package `NWME22WW`, or whatever the OEM ships it as, sometimes only downloadable/flashable from Windows). Other users updated to the same or newer CSME version and **still hit the hang**, so it is not a guaranteed fix.
- Workarounds tried and their outcome:
  - Disabling RC6 (`Render Standby` off in BIOS if available, or `i915.enable_rc6=0` via a currently-out-of-tree kernel patch) — stops the hangs for some, but increases power draw/heat and the module parameter isn't in mainline (was removed years ago; devs are hesitant to re-add it).
  - `i915.enable_dc=0` (disable display C-states) — did not help, since the bug is in the GT/render power states, not display.
  - `i915.enable_guc=0`/`=2` — GuC is mandatory on Meteor Lake, disabling it just prevents boot.
  - Switching to `xe` — inconsistent; some report fewer hangs, others report the exact same TLB-invalidation timeout on `xe` too (confirming it's a hardware/firmware issue, not i915-specific), and at least one user found `xe` *less* stable (silent hard lockups, failed resumes) than `i915` on their hardware.
  - Lower power/thermal profiles (Balanced/Power-saver instead of Performance) reduce frequency for some users — which is a direct trade-off against fix #2 in this README (performance mode needed for full GPU use).
- As of the most recent activity, the original reporter says the freezes stopped happening on their machine for the last ~6 months with unchanged firmware, suggesting whatever fixes this may partly be on the driver/kernel side rather than firmware alone — but this isn't confirmed as a general resolution, and the issue is still open upstream.

**Practical takeaway for this laptop**: no guaranteed fix exists yet. If freezes start happening more than "rare":
1. Check installed BIOS/ME firmware and update via Lenovo's site if a newer Intel ME/CSME package is available (check current version with `cat /sys/class/mei/mei0/fw_ver`).
2. Watch [issue #14469](https://gitlab.freedesktop.org/drm/i915/kernel/-/issues/14469) for updates.

### 7. Firefox from Snap breaks Intel Arc hardware acceleration

The Snap build of Firefox (Ubuntu's default) has a known bug where it fails to use Intel Arc's graphics acceleration (VA-API/hardware video decode, WebGL rendering offload), unlike the `.deb` build.

Root cause tracked upstream: [Mozilla Bugzilla #1994248 — "Firefox snap doesn't support hardware acceleration for modern GPUs"](https://bugzilla.mozilla.org/show_bug.cgi?id=1994248) (open, unconfirmed as of the last check). The report is filed against an AMD Radeon RX 9070, but the root cause is the same for Intel Arc: the Snap is built on Ubuntu's `core22` base, which bundles a Mesa version too old to have driver support for newer GPU silicon (Mesa 25.0.7+ is needed; `core22` predates it). Firefox falls back to CPU-only decoding when it can't initialize hardware acceleration, driving CPU usage to ~100% during video playback. A related earlier bug on the same root cause, already fixed once for older Intel iGPUs: [Bugzilla #1760941 — "Update Snap to core22 to have an intel-media-driver version that supports Iris Xe"](https://bugzilla.mozilla.org/show_bug.cgi?id=1760941) — confirming this has repeatedly been an issue of the Snap's bundled Mesa/media-driver lagging behind new Intel GPU generations, Arc included.

Fix: remove the Snap package and reinstall Firefox from the official `.deb` (Mozilla PPA or Mozilla's `.deb` archive):
```
sudo snap remove firefox
sudo add-apt-repository ppa:mozillateam/ppa
sudo apt update
sudo apt install firefox
```
**Gotcha 1 — apt pin required.** On Ubuntu 26.10 the archive's `firefox` is a transitional package (`1:1snap1-...`) that just installs the Snap. Its `1:` epoch makes it "newer" than the PPA's real `.deb` (`157.0+build1-...~mt1`), so after removing the Snap `apt install firefox` says "already the newest version" and does nothing. Pin the PPA:
```
sudo tee /etc/apt/preferences.d/mozilla-firefox <<'EOF'
Package: *
Pin: release o=LP-PPA-mozillateam
Pin-Priority: 1001
EOF
sudo apt install firefox --allow-downgrades
apt-cache policy firefox | head -3   # confirm the ~mt1 version from ppa.launchpadcontent.net wins
```

**Gotcha 2 — duplicate AppArmor profile.** The PPA `.deb` ships an old confining profile `/etc/apparmor.d/usr.bin.firefox`, which has the same name (`firefox`) as Ubuntu's permissive `/etc/apparmor.d/firefox` and doesn't allow `userns`. With `kernel.apparmor_restrict_unprivileged_userns = 1` Firefox then fails with `Sandbox: CanCreateUserNamespace() unshare(CLONE_NEWPID): EPERM`, D-Bus `AccessDenied` errors, and a crash (GTK can't spawn `bwrap` for icon loading). Disable the old profile and reload the permissive one:
```
sudo ln -sf /etc/apparmor.d/usr.bin.firefox /etc/apparmor.d/disable/usr.bin.firefox
sudo apparmor_parser -R /etc/apparmor.d/usr.bin.firefox
sudo apparmor_parser -r /etc/apparmor.d/firefox
```
(Status: workaround applied; end-to-end confirmation that Firefox launches cleanly afterwards is still pending.)

Note: removing the Snap deletes `~/snap/firefox`; only a `snap saved` snapshot remains (in `/var/lib/snapd/snapshots/`, root-only), so export/sync the profile *before* removing the Snap.

### 8. Howdy (IR face login) — built from source, working end-to-end

This laptop's IR camera (`Bison Electronics`, device `/dev/video2`, capture-capable, separate USB interface `1.2` from the RGB webcam on `1.0`) supports Windows-Hello-style face login via [Howdy](https://github.com/boltgolt/howdy). There is no pre-built `.deb` for Ubuntu 26.04 (`resolute`) yet — the `ppa:boltgolt/howdy` PPA only publishes up to `questing` (25.10) as of this writing — so it's built from source. Loosely based on the community install guide from [howdy issue #1135](https://github.com/boltgolt/howdy/issues/1135) (written for Fedora 44, same underlying problem of no packages for the newest OS release), adapted for Debian/Ubuntu, using a **venv instead of `pip --break-system-packages`** to avoid touching the system Python.

Full working procedure, in order:

**1. Install build dependencies:**
```
sudo apt install -y git curl meson bzip2 python3-dev python-is-python3 make cmake g++ \
  libpam0g-dev libinih-dev libevdev-dev libopencv-dev python3-opencv python3-pip pkg-config
```
(`python-is-python3` and `libevdev-dev` aren't in the original Fedora guide — Debian/Ubuntu need both; without them `meson setup` fails, the first looking for `/usr/bin/python`, the second for the missing `libevdev` pkg-config dependency.)

**2. Clone and build:**
```
git clone https://github.com/boltgolt/howdy ~/howdy
cd ~/howdy
meson setup build
meson compile -C build
sudo meson install -C build
```

**3. Download the face-recognition models** (a helper script is already installed, no manual `curl`/`bzip2` needed like on Fedora):
```
cd /usr/local/share/dlib-data
sudo bash install.sh
```

**4. Install `dlib`/`elevate` in an isolated venv** (instead of `pip install --break-system-packages` into the system Python — Ubuntu's system pip is externally-managed by design and there's no need to fight that just for two packages):
```
sudo python3 -m venv --system-site-packages /opt/howdy-venv
sudo /opt/howdy-venv/bin/pip install dlib elevate
```
`--system-site-packages` lets the venv still see the apt-installed `python3-opencv` without reinstalling it.

**5. Point Howdy's build at the venv's interpreter and reinstall** (`python_path` is a real meson option — it configures both the CLI wrapper script and the compiled PAM module's embedded Python path):
```
cd ~/howdy
meson configure build -Dpython_path=/opt/howdy-venv/bin/python3
meson compile -C build
sudo meson install -C build
```
Verify: `head -1 /usr/local/bin/howdy` should show `/opt/howdy-venv/bin/python3`, and `strings /usr/local/lib/x86_64-linux-gnu/security/pam_howdy.so | grep howdy-venv` should match.

**6. Fix the PAM module search path (Debian/Ubuntu-specific, not needed on Fedora)**: Meson installs `pam_howdy.so` to `/usr/local/lib/x86_64-linux-gnu/security/`, but PAM only looks in `/lib/x86_64-linux-gnu/security/` — without this symlink, PAM silently ignores the `pam_howdy.so` line later and just falls through to password, with no visible error:
```
sudo ln -sf /usr/local/lib/x86_64-linux-gnu/security/pam_howdy.so /lib/x86_64-linux-gnu/security/pam_howdy.so
```

**7. Set the camera device and add a face:**
```
sudo howdy config
```
Set `device_path = /dev/video2` under `[video]`, save and exit. Then:
```
sudo howdy add
sudo howdy test
```

**8. Tune detection thresholds** — the defaults were miscalibrated for this camera/IR sensor combo. Symptoms and fixes actually needed on this laptop:
- `howdy test` showed a clean, well-lit IR image but was marked `DARK FRAME` — the IR emitter was fine, `dark_threshold` (default `60`) was just below this camera's normal average frame darkness (~68.5). Fixed by raising it:
  ```
  sudo sed -i 's/^dark_threshold = 60/dark_threshold = 80/' /usr/local/etc/howdy/config.ini
  ```
- `sudo whoami` sometimes worked, sometimes hit `Failure, timeout reached` (visible as the scan circle flickering green/red without locking a match in time) — the default `timeout = 4` / `certainty = 3.5` were too tight for a reliable match. Fixed by relaxing both slightly (`certainty` above 5 is not recommended, 4.2 stays well under that):
  ```
  sudo sed -i 's/^timeout = 4/timeout = 6/' /usr/local/etc/howdy/config.ini
  sudo sed -i 's/^certainty = 3.5/certainty = 4.2/' /usr/local/etc/howdy/config.ini
  ```
(**Note**: `sudo howdy config` opens the file in `nano`/`$EDITOR` — if you edit it that way instead of `sed`, make sure you actually save with `Ctrl+O` before exiting; a silent no-op edit was the initial cause of the `dark_threshold` fix not taking effect here.)

**9. Wire Howdy into PAM for `sudo`, `polkit`, and GDM login** — always as `auth sufficient`, never `required`, so a failed/no camera falls through to the normal password prompt instead of locking you out:
```
sudo cp /etc/pam.d/sudo /etc/pam.d/sudo.bak-pre-howdy
sudo cp /etc/pam.d/gdm-password /etc/pam.d/gdm-password.bak-pre-howdy
sudo cp /usr/lib/pam.d/polkit-1 /etc/pam.d/polkit-1

sudo sed -i '/^@include common-auth/i auth\tsufficient\tpam_howdy.so' /etc/pam.d/sudo
sudo sed -i '/^@include common-auth/i auth\tsufficient\tpam_howdy.so' /etc/pam.d/polkit-1
sudo sed -i '/^auth.*pam_nologin.so/a auth\tsufficient\tpam_howdy.so' /etc/pam.d/gdm-password
```
Test without closing the current session first (in case something needs reverting from the `.bak-pre-howdy` copies):
```
sudo -k
sudo whoami
```
Should trigger the IR camera before falling back to password if face auth fails.

### 9. Flutter SDK (installed in ~/dev/flutter)

Installed from the stable channel with a shallow clone and added to `PATH`:

```bash
git clone --depth 1 -b stable https://github.com/flutter/flutter.git ~/dev/flutter
echo 'export PATH="$HOME/dev/flutter/bin:$PATH"' >> ~/.bashrc && source ~/.bashrc
```

The first `flutter doctor` run reported Flutter 3.47.6 / Dart 3.13.5 and missing: Linux desktop toolchain, Chrome, Android SDK.

Linux desktop dependencies:

```bash
sudo apt install clang cmake ninja-build libgtk-3-dev mesa-utils
```

Web target: needs Chrome/Chromium, or set `CHROME_EXECUTABLE` to another browser binary.

Android (optional): install Android Studio or the cmdline-tools, then:

```bash
flutter config --android-sdk <path>
flutter doctor --android-licenses
```

Verify with `flutter doctor`.

### 10. OLED display: recommended GNOME extensions

On an OLED panel, static UI elements (the GNOME top bar in particular) are the main burn-in risk, and it's also where the panel looks best with transparency/blur. Two extensions help; install them from Extension Manager (`sudo apt install gnome-shell-extension-manager`) or [extensions.gnome.org](https://extensions.gnome.org):

- **Hide Top Bar** — auto-hides the top bar (intellihide) so the same pixels aren't lit all day. Useful on OLED to avoid burn-in from the static bar/clock/indicators.
- **Blur My Shell** — adds blur to the top bar, overview, dash and panels. Pairs well with Hide Top Bar for a cleaner look.

Enable them after installing:
```
gnome-extensions enable hidetopbar@mathieu.bidon.ca
gnome-extensions enable blur-my-shell@aunetx
gnome-extensions list --enabled
```
(You may need to log out and back in the first time for GNOME to pick up newly installed extensions.)

**Recommended settings** — keep the top bar visible on the empty desktop, hide it over windows, and stop the Ubuntu Dock from flickering. With `ALL_WINDOWS` the dock re-evaluates every time the top bar hides or shows and moves the windows, so the dock and the bar keep triggering each other in a loop. Making the dock follow only the focused window breaks that loop:
```
S=~/.local/share/gnome-shell/extensions/hidetopbar@mathieu.bidon.ca/schemas
gsettings --schemadir $S set org.gnome.shell.extensions.hidetopbar enable-intellihide true    # visible on desktop, hidden over windows
gsettings --schemadir $S set org.gnome.shell.extensions.hidetopbar enable-active-window true  # only the focused window hides it
gsettings --schemadir $S set org.gnome.shell.extensions.hidetopbar mouse-sensitive false      # no top-edge reveal: its pressure barrier makes the pointer stick at the top
gsettings set org.gnome.shell.extensions.dash-to-dock intellihide-mode 'FOCUS_APPLICATION_WINDOWS'  # fixes dock show/hide flicker
```
- Don't turn `enable-intellihide` off: the bar then stays hidden on the empty desktop too.
- If the dock "flickers" only when you reveal it over a maximized window (it appears for a frame and disappears; clicks still work), that is the direct-scanout bug, not intellihide — see fix #17.
- If it keeps toggling show/hide on its own at the edge, set `gsettings set org.gnome.shell.extensions.dash-to-dock intellihide false`. The dock then appears only when the mouse reaches the bottom edge.
- With `mouse-sensitive true`, the bar reveals on a top-edge push, but its pressure barrier holds the pointer there for a moment. Lowering `pressure-threshold` (default 100) and `pressure-timeout` (default 1000 ms) reduces that. With it off, open the bar with the Activities overview (Super).

### 11. Wi-Fi: disable power saving

Wi-Fi power saving is **on** by default (`iw dev wlp0s20f3 get power_save` → `Power save: on`) and hurts throughput/latency. Turn it off temporarily to test (lost on reboot):
```
sudo iw dev wlp0s20f3 set power_save off
iw dev wlp0s20f3 get power_save    # Power save: off
```
Make it permanent via NetworkManager (`2` = disabled, `3` = enabled):
```
sudo tee /etc/NetworkManager/conf.d/wifi-powersave.conf <<'EOF'
[connection]
wifi.powersave = 2
EOF
sudo systemctl restart NetworkManager
```
Slightly higher battery use. Other things worth checking: connect on 5/6 GHz (`iw dev wlp0s20f3 link`), set the regulatory domain (`sudo iw reg set IT`), keep `linux-firmware` updated.

### 12. NTSYNC (Wine/Proton gaming sync) — remember to enable

The kernel ships the `ntsync` module (`/lib/modules/<kernel>/kernel/drivers/misc/ntsync.ko.zst`) but it is **not loaded by default**, so `/dev/ntsync` doesn't exist. Wine/Proton builds that support NTSYNC (recent Wine, Proton-GE/CachyOS) use it for much faster Windows sync primitives than esync/fsync, and fall back otherwise.

Load it now and on every boot:
```
sudo modprobe ntsync
echo ntsync | sudo tee /etc/modules-load.d/ntsync.conf
```
Verify:
```
ls -l /dev/ntsync      # must exist and be accessible to your user
lsmod | grep ntsync
```
If the device isn't accessible to your user, check the permissions on `/dev/ntsync` (a udev rule with `TAG+="uaccess"` fixes it). In games, confirm your Wine/Proton build actually picks it up (e.g. Proton-GE logs `ntsync`).

### 13. Brightness shortcuts (Super + - / Super + +)

Custom GNOME shortcuts to quickly set the `intel_backlight` brightness: **Super+minus** → 0 (backlight fully off, OLED goes black) and **Super++** → 25%. `sudo` can't prompt from a shortcut, so `brightnessctl` must work **without sudo**. The `brightnessctl` package already ships `/usr/lib/udev/rules.d/90-brightnessctl.rules`, which makes `/sys/class/backlight/*/brightness` group-writable for `video` at boot (`-rw-rw-r-- root video`). The only missing piece is adding your user to the `video` group:
```
sudo usermod -aG video $USER    # then log out and back in
```
Group changes only apply to new sessions: GNOME shortcuts need a full logout/login, while in a terminal `newgrp video` works immediately. Verify:
```
id -nG | grep -w video
brightnessctl -d intel_backlight s 25%    # must work without sudo
```
Create the shortcuts:
```
base=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings
k=org.gnome.settings-daemon.plugins.media-keys.custom-keybinding
gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "['$base/bright0/', '$base/bright25/']"
gsettings set $k:$base/bright0/ name 'Brightness 0'
gsettings set $k:$base/bright0/ command 'brightnessctl -d intel_backlight s 0'
gsettings set $k:$base/bright0/ binding '<Super>minus'
gsettings set $k:$base/bright25/ name 'Brightness 25%'
gsettings set $k:$base/bright25/ command 'brightnessctl -d intel_backlight s 25%'
gsettings set $k:$base/bright25/ binding '<Super>plus'
```
`intel_backlight` max is 992, so 25% ≈ 248. See also fix #5 (backlight device selection after resume).

### 14. Lid close does not suspend (`intel_quickspi` / Intel THC) — workaround

Symptom: with `HandleLidSwitch=suspend` (default) and GNOME's `lid-close-battery-action` = `suspend`, closing the lid does nothing — the machine stays on with the screen off, and `journalctl -u systemd-logind` shows `Lid closed.` followed by `Suspending...` every ~30 seconds (`Operation 'suspend' finished` a few seconds later). Hundreds of attempts in one boot, battery drained.

Cause: the Intel Touch Host Controller driver (`intel_quickspi`, PCI `0000:00:10.0`, touchscreen/pen Goodix `27C6:012D`) fails its suspend callback, so the kernel aborts the whole transition:

```
intel_quickspi 0000:00:10.0: timeout for waiting TxDMA completion
intel_quickspi 0000:00:10.0: Write SET_POWER command failed, ret = -110
PM: pci_pm_suspend(): quickspi_suspend [intel_quickspi] returns -110
PM: Some devices failed to suspend, or early wake event detected
systemd-sleep: Failed to put system to sleep. System resumed again: Connection timed out
```

This is **not** a logind/GNOME misconfiguration. Only `s2idle` is available on this platform (`/sys/power/mem_sleep` = `[s2idle]`, no `deep`), so falling back to S3 is not an option.

The same failure also leaves the controller wedged after a few cycles: the touchscreen stays enumerated (`ID_INPUT_TOUCHSCREEN=1`, `/dev/input/event6`) but delivers no events. Recover without rebooting:
```
sudo sh -c 'echo 0000:00:10.0 > /sys/bus/pci/drivers/intel_quickspi/unbind
             sleep 1
             echo 0000:00:10.0 > /sys/bus/pci/drivers/intel_quickspi/bind'
```

Workaround: `scripts/quickspi-thc-sleep-hook.sh` unbinds the THC PCI device in the `pre` phase and rebinds it in `post`, so suspend succeeds and the touchscreen/pen are re-probed on resume. The touchpad (`SYNA2BA6:00`, I2C) is unaffected.

Install:
```
sudo install -o root -g root -m 0755 scripts/quickspi-thc-sleep-hook.sh \
    /usr/lib/systemd/system-sleep/quickspi-thc.sh
```
Verify a cycle (screen goes off and comes back, then `journalctl -t quickspi-thc-sleep` shows the unbind/rebind, and `systemctl status systemd-suspend.service` is successful):
```
systemctl suspend
```
Remove the workaround once the kernel/firmware fixes the driver:
```
sudo rm /usr/lib/systemd/system-sleep/quickspi-thc.sh
```

### 15. NVIDIA dGPU never powers off at idle (RTD3 broken on kernel 7.3) — driver patch via DKMS

**Symptom:** with nothing using the NVIDIA GPU, it stays powered (`P8`, ~4 W on its own, 4–8 W more for the whole system once PCIe/package C-states are counted):
```
grep "Runtime D3" /proc/driver/nvidia/gpus/*/power           # "Not supported"
cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status   # "active"
```
even though `NVreg_DynamicPowerManagement=2` is set and `/run/nvidia_runtimepm_supported` exists.

**Cause:** since 615 the driver probes the GPU from a kernel thread (`nv-probe`, `nv_pci_probe_deferred_worker()` in `nvidia/nv-pci.c`). On kernel 7.3 kernel threads have an empty root (`nullfs`, "fs: let idle threads share init_fs"), so `filp_open("/sys/bus/pci/devices/<id>/config")` in `nv_get_pci_sysfs_config()` fails with `-ENOENT`. The driver stores that handle in `nvl->sysfs_config_file`, and `nv_dynamic_power_available()` (`nvidia/nv.c`) simply returns `nvl->sysfs_config_file != NULL`, so runtime PM is reported as unsupported. This is a deliberate kernel change, not a kernel bug: **Ubuntu kernel 7.3.0-11 (= upstream 7.3.1) does not fix it, and neither does driver 620.73.04** — the 620 code path is unchanged (plain `filp_open()`, still called from the `nv-probe` kthread). Verified on 2026-12-02, and re-verified on 2026-12-08 for Ubuntu kernel **7.3.0-15** and its prebuilt 620.73.04 module (still no `userspace_init_fs` reference in the shipped `nvidia.ko`; the kernel still exports `userspace_init_fs`). **Upstream driver 620.85.02 (2026-12-01) does fix it**, by removing the `sysfs_config_file` mechanism entirely (`nv_get_pci_sysfs_config()`/`filp_open()` gone from `nv-pci.c`, the field gone from `nv-linux.h`, `nv_dynamic_power_available()` no longer gated on it in `nv.c`); the author of [NVIDIA PR #1512](https://github.com/NVIDIA/open-gpu-kernel-modules/pull/1512) tested 620.85.02 unpatched on kernel 7.3.4 with RTD3 `Enabled (fine-grained)`. Ubuntu had **not** packaged 620.85.02 as of 2026-12-08 (candidate still `620.73.04-0ubuntu0.26.10.1`; [LP #2180137](https://bugs.launchpad.net/bugs/2180137) confirmed 2026-12-05), so the local patch below is still required on Ubuntu.
- Reports: [CachyOS forum thread](https://discuss.cachyos.org/t/nvidia-open-615-78-08-dgpu-runtime-d3-not-supported-on-linux-cachyos-7-3-0-4-works-on-lts-6-18-55-2/38181), [linux-cachyos PR #1096](https://github.com/CachyOS/linux-cachyos/pull/1096)
- Patch: [0004-Open-sysfs-config-from-the-userspace-root-on-7.3.patch](https://raw.githubusercontent.com/CachyOS/kernel-patches/master/7.3/misc/nvidia/0004-Open-sysfs-config-from-the-userspace-root-on-7.3.patch) — wraps the `filp_open()` in `scoped_with_init_fs()` on 7.3+. Copy with paths adapted to the DKMS tree: `scripts/nvidia-rtd3-kernel-7.3-620.patch` (regenerated against 620.73.04; `scripts/nvidia-rtd3-kernel-7.3.patch` is the original 615 copy).

**Fix:** patch the source tree and build via DKMS. The script handles both a fresh prebuilt install and the "already upgraded to 620" case:
```
sudo apt install dkms
sudo scripts/apply-nvidia-rtd3.sh          # apply / refresh
sudo scripts/apply-nvidia-rtd3.sh --check  # status only, changes nothing
sudo scripts/apply-nvidia-rtd3.sh --undo   # restore the prebuilt module
```
When run after an `apt upgrade` that already installed `nvidia-dkms-620-open`, it patches `/usr/src/nvidia-<version>`, force-rebuilds the module (`dkms remove --all` + `dkms install --force`) and verifies that `modinfo -n -k <kernel>` resolves to `updates/dkms/`. It dry-runs the package's own DKMS patches on a copy first (honouring `PATCH_MATCH`), and checks/imports the Secure Boot MOK key. The driver version is **auto-detected** from the installed 620-open packages (the script does not upgrade the driver itself — `apt` does), and on versions carrying the upstream fix (≥ 620.85.02, detected by the absence of `sysfs_config_file`) the local patch is skipped; `--check` reports version and patch state, `--undo` then just removes the DKMS package. Do not use the stale `~/apply-nvidia-rtd3.sh` in `$HOME` (hardcoded to 615.71.09): use `scripts/apply-nvidia-rtd3.sh` in this repo.

Upgrading from 615 to 620:
```
sudo apt update
sudo apt full-upgrade
sudo reboot                                # optional: confirms 620 is still affected
sudo scripts/apply-nvidia-rtd3.sh
sudo reboot
```

Kernel 7.3.0-15 update (2026-12-08): `apt upgrade` installed kernel `7.3.0-15.15` plus the Ubuntu prebuilt `linux-modules-nvidia-620-open-7.3.0-15-generic` (driver still **620.73.04, unpatched** — verified on the .deb: no `userspace_init_fs` reference; the patched DKMS module has exactly one more undefined symbol). This kernel does not fix the bug either (same 7.3 nullfs behaviour). During the upgrade the DKMS `header_postinst` autoinstall built the patched module for `-15` from the already-patched `/usr/src`, but installed **only `nvidia.ko`** into `updates/dkms/` and refused the other four modules (`already installed at version 620.73.04, override by specifying --force`), leaving a mixed DKMS/prebuilt state for `-15` (`dkms status`: *Differences between built and installed modules*). Run the script **before** rebooting (it builds for every kernel with headers on disk, not just the running one; running it after booting into `-15` would need a second reboot to load the rebuilt modules): it force-installs all five modules for `7.3.0-10`, `-11` and `-15` into `updates/dkms/` (for `-10` archiving the leftover 615-open prebuilts), verifies `modinfo` for each, and finds the MOK key already enrolled. The `-15` initrd contains no NVIDIA modules, so no initrd regeneration is needed afterwards. At documentation time the machine was still booted on `-11` (`Runtime D3: Enabled (fine-grained)`, `runtime_status: suspended`), with the `-15` reboot pending — note the script's trailing "expected: `uname -r`" line refers to the kernel running when the script was invoked, not the one you boot into next.

Pitfalls learned the hard way:
- **`apt upgrade` alone is not enough.** 615 is now a transitional package and `apt full-upgrade` installs 620, but with the **prebuilt unpatched module**: RTD3 goes back to "Not supported".
- **Do not apply the old dmem patch.** The `dmem_cgroup_register_region()` build fix is only needed for the plain 615 source; 620 already handles both prototypes (`NV_DMEM_CGROUP_REGISTER_REGION_HAS_INIT_ARG`). Adding `~/nvidia-dmem-7.3.patch` to a 620 tree breaks the build.
- **DKMS refuses to overwrite an identical module.** With the 620 prebuilt module for the same kernel installed, `dkms install` says `Module ... already installed at version 620.73.04, override by specifying --force` and leaves the prebuilt in place. The script always uses `dkms install --force`.
- **`dkms status` can lie.** It may report "installed" even when the prebuilt module is still the one that will load (or show a transient state). Check `modinfo -n -k <kernel> nvidia` instead.
- Patch the source **before** installing `nvidia-dkms-620-open` when coming from the prebuilt driver: its postinst builds immediately.
- Updates of `nvidia-kernel-source-620-open` overwrite `/usr/src` → rerun the script. Kernel updates rebuild from the already-patched source.
- **A kernel update alone does not fix RTD3, and neither does the Ubuntu prebuilt module shipped for the new kernel** (7.3.0-15 ships the same unpatched 620.73.04). "Upstream fixes it" ≠ "Ubuntu ships it": check the `Candidate` in `apt-cache policy nvidia-dkms-620-open` before assuming a new driver release (e.g. upstream 620.85.02) is installed.
- **After a kernel upgrade the DKMS autoinstall can leave a mixed state** (patched `nvidia.ko` in `updates/dkms/`, the other four modules still the Ubuntu prebuilt, same-version refusal). Functionally RTD3 already works in that state, but rerun the script (before rebooting) to force-install all five modules uniformly and verify with `modinfo`.

**Verify** after reboot:
```
modinfo -n nvidia                                            # .../updates/dkms/nvidia.ko.zst
grep "Runtime D3" /proc/driver/nvidia/gpus/*/power           # Enabled (fine-grained)
cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status   # suspended (~25 s after last use)
```
**Result (2026-12-02, driver 620.73.04, kernel 7.3.0-11-generic):** `Runtime D3 status: Enabled (fine-grained)`, `runtime_status: suspended`, module loaded from `/lib/modules/7.3.0-11-generic/updates/dkms/nvidia.ko.zst` and signed with the enrolled `16IAH10 Secure Boot Module Signature key`.

**Result (2026-12-08, kernel 7.3.0-15 installed, script run before reboot):** all five DKMS modules in `updates/dkms/` for `7.3.0-10`, `-11` and `-15` (`modinfo -n -k <kernel>` verified per module), `dkms status` clean on all three kernels, `U userspace_init_fs` present in the `-15` `nvidia.ko` (patched), MOK already enrolled; still booted on `-11` at documentation time with `Runtime D3: Enabled (fine-grained)` / `suspended`, `-15` reboot verification pending (commands above).

**Don't measure with `nvidia-smi`, nvtop or Mission Center** — they open `/dev/nvidia0` through NVML and wake the GPU (it then shows P4/~4–10 W). Mission Center in particular keeps it awake permanently while open. Read `runtime_status` and the battery draw instead:
```
awk '{print $1/1e6" W"}' /sys/class/power_supply/BAT*/power_now   # slow average, wait ~1 min
```
`nvidia-powerd` (Dynamic Boost) can stay enabled: with RTD3 working the GPU suspends with it running.

**GNOME holding the dGPU: the udev `mutter-device-ignore` rule is no longer needed.** Before this fix, gnome-shell kept the NVIDIA open ([mutter#2969](https://gitlab.gnome.org/GNOME/mutter/-/work_items/2969)) and `scripts/fix-nvidia-idle.sh` tagged the card `mutter-device-ignore` so GNOME would leave it alone — at the cost of the **HDMI port (wired to the NVIDIA) not working** under GNOME, and a black screen if the MUX is set to dGPU-only. Tested 2026-11-20 with the rule removed (`sudo scripts/fix-nvidia-idle.sh --undo` + reboot): gnome-shell does hold `/dev/nvidia0`, `/dev/nvidiactl`, `/dev/nvidia-modeset` and the NVIDIA render node open, yet with RTD3 working the dGPU stays `suspended` (0 ms active over a 30 s sample, no external display). So keep the rule off and HDMI works again. Still to check: per an [NVIDIA forum report](https://forums.developer.nvidia.com/t/wayland-on-hybrid-laptop-gpu-will-not-suspend-after-unplugging-hdmi/346106) (GNOME 48) the dGPU can stay `active` after an HDMI monitor is unplugged, until reboot.

### 16. VRR causes performance issues — keep it off

On this laptop, **VRR** caused performance issues. Keep it off in Settings → Displays. If you still need the post-resume brightness workaround (fix #5), use `toggle-vrr.sh kick`, which restores the original state after the modeset.

**Mutter's unredirect (direct scanout) is a different thing: keep it enabled.** Disabling it globally — e.g. with the `unredirect@vaina.lt` extension, which is installed but should stay off — costs performance and power. If you disabled it to stop the top bar or the dock from vanishing over maximized windows, revert that: Hide Top Bar already inhibits unredirection only while the panel is visible, and fix #17 does the same for the Ubuntu Dock.

### 17. Ubuntu Dock vanishes/flickers over maximized windows (Hide Top Bar + direct scanout)

**Symptom:** with Hide Top Bar and the Ubuntu Dock on autohide, maximize a window, let the top bar hide, then move the pointer to the dock edge. The dock animation plays for a frame and the dock disappears or flickers rapidly. Clicks still reach the dock. Wayland only.

**Cause:** Mutter **direct scanout** (unredirect). With the panel hidden, the maximized window covers the whole monitor and becomes a scanout candidate, so the compositor is bypassed and anything drawn on top (the dock) is overwritten. Ubuntu Dock 109 only inhibits unredirection for real fullscreen windows (`inhibitsUnredirection` in `docking.js`), not for maximized windows with the panel hidden. Hide Top Bar has its own inhibition for the panel, which is why only the dock glitches.

**Fix:** make the dock inhibit unredirection while it is visible with autohide enabled:

```diff
         case State.SHOWN:
-            return !!this._monitor?.inFullscreen;
+            return !!this._monitor?.inFullscreen || this.autohideEnabled;
```

`scripts/fix-ubuntu-dock-scanout.sh` applies it (idempotent, with backup/undo):

```
scripts/fix-ubuntu-dock-scanout.sh              # patch the packaged extension (sudo)
scripts/fix-ubuntu-dock-scanout.sh --user       # no root: patched copy in ~/.local/share
scripts/fix-ubuntu-dock-scanout.sh status       # what is patched / what will load
scripts/fix-ubuntu-dock-scanout.sh check        # exit 0 if the fix is active
scripts/fix-ubuntu-dock-scanout.sh undo         # revert
```

It is not a source-tree patch: it edits the installed extension in place, so there is nothing to rebuild. The target is `/usr/share/gnome-shell/extensions/ubuntu-dock@ubuntu.com/docking.js`, `inhibitsUnredirection` getter (Ubuntu Dock 109). The script refuses to patch if the line is missing or no longer unique (upstream code change), keeps the original in `~/.local/state/ubuntu-dock-scanout/`, and verifies the result (JavaScript syntax check when `node` is available).

**Status (2026-12-02):** applied and active on this machine — dock v109, Wayland, `autohide=true`, `intellihide=true`; GNOME loads the patched system copy. `gnome-shell-ubuntu-extensions` updates replace `docking.js`, so re-run `scripts/fix-ubuntu-dock-scanout.sh` after an extension update (the status will then report `NOT ACTIVE` until you do).

Run it as your normal user, **without `sudo`**: the script calls `sudo` itself and keeps its backup in your home (running the whole script with `sudo` would put the backup in `/root` and break `undo`).

Log out and back in: extension JS is loaded only at session start. `--system` is the default; `--user` needs no root but shadows the packaged extension (Ubuntu updates to the dock are ignored) until `undo`.

Why not just disable unredirect globally? That costs performance/power (see fix #16) and is unnecessary: this inhibits it only while the dock is on screen, exactly like Hide Top Bar does for the panel.

Upstream: [ubuntu/dash-to-dock#2749](https://github.com/ubuntu/dash-to-dock/issues/2749), proposed fix in [#2753](https://github.com/ubuntu/dash-to-dock/pull/2753).

### 18. Waydroid crash-loops on hybrid Intel+NVIDIA (`surfaceflinger`: "output buffer not gpu writeable")

**Symptom:** Waydroid stopped working although nothing had been updated. `waydroid status` reports `Session: RUNNING` / `Container: RUNNING` but `IP address: UNKNOWN`, there is no DHCPDISCOVER for `waydroid0` in `journalctl -u waydroid-container`, and no Android GUI ever appears. In the journal, init restarts `surfaceflinger` every ~5 s (`Service 'surfaceflinger' ... received signal 6`), and `~/.local/share/waydroid/data/system/dropbox/` fills with `SYSTEM_TOMBSTONE@*.txt.gz` whose abort message is `'output buffer not gpu writeable'` (`RenderEngine::validateOutputBufferUsage` ← `Cache::primeShaderCache`), plus cascading `system_server_crash` (`DEAD_OBJECT`) entries. Android never finishes booting. To stop the loop while investigating: `waydroid session stop`.

**Cause:** a boot-time race between the two DRM drivers for the numbers of `/dev/dri/renderD*`. Which driver registers first differs between boots, so the same name can be a different GPU:

```
for f in /sys/class/drm/renderD*/device/uevent; do echo "$f: $(grep ^DRIVER= $f) $(grep ^PCI_SLOT_NAME= $f)"; done
ls -l /dev/dri/by-path/   # authoritative: pci-0000:00:02.0 = Intel, pci-0000:01:00.0 = NVIDIA on this machine
```

On 2026-12-04…07 `renderD129` happened to be the Intel iGPU (`xe`, PCI `00:02.0`) and Waydroid worked; on 2026-12-08 the order flipped — `renderD129` became the NVIDIA dGPU and `renderD128` the Intel iGPU — and it broke with no software change whatsoever.

Waydroid (1.6.3, MAINLINE vendor here) makes this fragile because the GPU choice is **frozen at `waydroid init`/upgrade time** in *two* places, both generated from whichever non-NVIDIA node `tools/helpers/gpu.py:getDriNode()` happened to find at that moment (it already skips driver `nvidia` — correct at generation time, stale after a reboot):

1. `gralloc.gbm.device=/dev/dri/renderDxxx` in `/var/lib/waydroid/waydroid_base.prop` (copied into `/var/lib/waydroid/waydroid.prop` at each session start);
2. a single bind-mount in `/var/lib/waydroid/lxc/waydroid/config_nodes`: `lxc.mount.entry = /dev/dri/renderDxxx dev/dri/renderDxxx none bind,...` — inside the container, only that one host node exists.

If either points at the NVIDIA node, GBM buffers are allocated on NVIDIA while EGL/Vulkan use Mesa/Intel (`ro.hardware.gralloc=gbm`, `ro.hardware.egl=mesa`, `ro.hardware.vulkan=intel`) — hence "output buffer not gpu writeable". Fixing only one of the two files is **not** enough: with only `waydroid_base.prop` corrected, Android still never sees the Intel node because `config_nodes` keeps mounting only the NVIDIA one (this exact half-fix was tried first on 2026-12-08 and failed identically). Second gotcha: in `config_nodes` the destination token has no leading slash (`dev/dri/renderDxxx`), so a `sed` for `/dev/dri/renderD[0-9]+` rewrites only the source and leaves a confusing/fragile src≠dst mismatch — rewrite the `renderD*` basename instead, keeping source and destination identical as upstream generates them.

**Fix:** `scripts/fix-waydroid-gpu.sh` selects the first `/dev/dri/renderD*` whose kernel driver is not `nvidia` (mirroring upstream `gpu.py`) and rewrites **both** frozen locations to that node; `DRY_RUN=1` previews without writing. Run it once now, and install the companion unit so it re-runs at every boot (after `systemd-udev-settle`, when the nodes exist):

```bash
sudo install -m755 scripts/fix-waydroid-gpu.sh /usr/local/bin/waydroid-gpu-fix.sh
sudo install -m644 scripts/waydroid-gpu-fix.service /etc/systemd/system/waydroid-gpu-fix.service
sudo systemctl daemon-reload
sudo /usr/local/bin/waydroid-gpu-fix.sh          # apply now: prints detected/selected/updated nodes
sudo systemctl enable --now waydroid-gpu-fix.service
```

Verify: both files name the same node, that node is the Intel one, and Android actually boots (no new tombstones; don't `waydroid init`/wipe — user data in `~/.local/share/waydroid/data` is intact and unrelated):

```bash
grep -H renderD /var/lib/waydroid/waydroid_base.prop /var/lib/waydroid/lxc/waydroid/config_nodes
waydroid session start   # then wait ~15-20 s
waydroid status          # IP address must be 192.168.240.x, not UNKNOWN
```

Re-run the script manually once after any `waydroid init`/upgrade too, since those regenerate the frozen values.

**Status (2026-12-08):** applied manually (script run from the home copy, both files corrected) and working — `waydroid status` reports `IP address: 192.168.240.112`, session/container `RUNNING`. The script and the boot-time unit live in `scripts/` in this repo; install the unit as above so the fix survives the next numbering flip on its own. Until the unit is installed, re-running the script after a boot where `waydroid status` shows `UNKNOWN` is the manual equivalent.

## TODO / to investigate

- Document any suspend/hibernate fixes needed for NVIDIA (there are `nvidia-suspend.service` / `nvidia-resume.service` / `nvidia-hibernate.service` units already hooked into systemd — verify whether they're sufficient or need overrides).
- Confirm whether updating the ME firmware via `fwupdmgr` actually reduces freeze frequency on this unit, and record the ME firmware version before/after.
