# Lenovo ThinkStation D30 hwmon driver

**v1.5.1 Reliability & Maintenance Update · 2026-12-26**

This read-only driver preserves the v1.5 sensor maps, labels and conversions.
The maintenance update improves DKMS upgrades, recovery and removal. On
2026-12-26 the owner upgraded the following system from v1.5, repeated the
installation without rebuilding or reloading, and verified automatic loading
after reboot.

| Item | Verified v1.5.1 configuration |
|---|---|
| Host | pve-d30, Proxmox VE, Linux 7.0.14-35-pve, x86_64 |
| DMI | LENOVO / 4353 / ThinkStation D30 |
| BIOS | A3KT70AUS |
| Controller | Nuvoton NCT6681, ID 0xB271, EC base 0x0A00 |
| Driver | DKMS 3.2.2-1~deb13u1, 1.5.1 installed and loaded, 1.5 build retained |
| Readings | 7 temperatures, 3 fan speeds, 7 voltages and intrusion alarm |

The owner observed 0.5°C steps on v1.5. DKMS signed v1.5.1 with SHA-512.
As with v1.5, the host logged a signature verification warning and allowed
loading. Signature trust and enforced Secure Boot compatibility remain unverified.

## Hardware and userspace contract

The module retains the virtual hwmon device `d30_hwmon-virtual-0`. The existing
DMI substring tests run before I/O. The driver reserves 0x2E–0x2F and reads
the chip ID. A family other than 0xB2xx now causes an immediate exit from
configuration mode and release of the ports, before logical-device selection.
Logical device 0x0B must be enabled at 0x0A00. An unknown or different BIOS
produces a warning. Compatibility with other firmware has not been established.

The driver reserves 0xA00–0xA02. It writes only the required configuration-mode
commands and selectors, serializes page/index access and restores the page.
The driver never writes to EC DATA or the intrusion port. It leaves firmware
settings, fan speeds, PWM and temperature limits untouched. Its read-only
interfaces comprise

- Seven `tempN_input` values in millidegrees Celsius with labels and diagnostic
  `tempN_raw_low` bytes. The signed word conversion is `(raw / 128) * 500`.
  Labels remain System temperature1–4, CPU Package (EC mirror), and System
  temperature7–8. The mirror label comes from prior controlled-load correlation.
- Three `fanN_input` words in RPM, labeled Fan1 Speed, Fan3 Speed and Fan7 Speed.
- Seven `inN_input` values in mV starting at zero. VIN1–3 and EC_VIN0/5 use
  8 mV per count. 3VCC and 3VSB use 16 mV per count.
- Optional `intrusion0_alarm`, bit 0 of 0x466. The driver never acknowledges
  the latch. If the port is busy, this attribute is hidden and the other 41
  remain available.

## Before installation

Use a **trusted, separate release checkout** with Bash and all supplied files.
DKMS builds and executes project configuration as root. System directories,
DKMS metadata, hooks and tools must be administrator-controlled. Do not run
from the DKMS tree or target source directory. Avoid simultaneous kernel
updates or direct DKMS operations. The scripts lock each other with `flock`.

The reference target is Proxmox VE on x86_64 with Debian DKMS 3.2.2-1~deb13u1.
The scripts expect DKMS 3 (3.0.11 or later for multi-version installation) with
standard /usr/src, /var/lib/dkms, /lib/modules and /etc/modules-load.d layouts,
GNU utilities including sha256sum, find, cmp, flock, kmod, make, a kernel toolchain and prepared
headers matching the running kernel. On PVE provision `dkms`, `build-essential`
and `proxmox-headers-$(uname -r)` in advance. Keep matching headers available
for future kernels. `lm-sensors` is optional. No package manager is invoked.
Other Linux systems need the same prerequisites and layout. They have no
separate validation claim. Nonstandard DKMS status, conflicting files,
mismatched loaded/disk versions and unsupported architectures stop preflight.

## Install or upgrade

After review and approval, run as root from the checkout.

```bash
./install.sh
```

1. The installer checks the kernel, loaded version, installed file and DKMS
   status. It rejects links or unexpected objects at managed destinations.
   It recognizes only the three matching source files and the exact one-line
   boot file `d30_hwmon` with a trailing newline. Custom boot content stops
   installation without being overwritten.
2. A healthy 1.5.1 is verified without reloading. Matching source left by a
   previous attempt can be reused. A matching added registration can be built,
   a valid build reused, an unloaded installation loaded and missing boot
   configuration created. Inspect broken or divergent state before retrying.
3. The installer stages source, builds for the running kernel and checks the
   candidate name, version and vermagic while the old module remains available.
   It requires a usable previous build for upgrades. It stops on a busy module.
4. Only the running kernel switches versions. DKMS uninstalls the old version
   while retaining its build, then installs the candidate. The installer checks
   the module file, loaded version, unique hwmon name and mandatory attributes
   before publishing missing boot configuration. A sensors display failure
   generates a warning.

### Recovery and other kernels

Before replacement the installer records DKMS installations on other kernels
and checks their module versions, paths and SHA-256 digests. It rechecks them
after activation, before publishing boot configuration. A mismatch fails the
upgrade. Rollback covers only the running kernel. Inspect the affected kernel
and version manually before rebooting or updating kernels. The installer
never attempts repairs on other kernels or requires headers for them.

A failed upgrade exits nonzero even after verified recovery. During activation,
the installer attempts to uninstall the candidate, reinstall the previous
build where needed, refresh dependencies and restore the prior loaded or
unloaded state. It verifies disk, runtime, required hwmon files when loaded
and boot state. A fresh installation has no previous module to restore.
Existing boot files are left in place. A failed new registration may leave
matching source for retry. Newly added failed candidates are cleaned up for
the running kernel when safe. Pre-existing registrations are preserved.

Recovery can fail after a power loss, external changes, signing failure,
unavailable build or failed DKMS operation. **Do not reboot blindly.** Inspect
the checks below, the reported phase, /var/lib/dkms/d30-hwmon and the boot
file. Resolve the reported problem before reinstalling the recorded version
with `dkms install -m d30-hwmon -v VERSION -k KERNEL`, refreshing
`depmod -a KERNEL` and restoring the original loaded state. Substitute the
recorded values. Verify again. Do not force installation over unknown files.

Earlier registrations and builds are deliberately retained. In the reference
Debian package, the kernel and header post-install hooks use the same wrapper.
With headers present and automatic installation enabled, DKMS selects the
latest registered version first. Keeping 1.5 alongside 1.5.1 therefore selects
1.5.1 on a new kernel and skips a target already using 1.5.1. A later hook
for an older kernel can also select 1.5.1. The installer itself switches
only the running kernel. It rejects newer registrations and refuses to mix
versions on DKMS 3.0.0–3.0.10, whose selection order differs.

**An added or built candidate can win even after a failed upgrade.** Check
`dkms status -m d30-hwmon` after any failure. If 1.5.1 remains registered,
resolve it before installing another kernel. Check all kernels and retain
recovery files. Rollback verifies the running kernel, not the next hook.
After validation and the recovery window, manually retire only exact
obsolete versions no kernel needs. Verify removal before deleting sources.
Catchable interruptions trigger best-effort cleanup. After a hard interruption
inspect disk, sysfs, registrations and boot state before retry. No persistent
transaction log exists.

## Verify

```bash
uname -r
dkms status -m d30-hwmon
modinfo -F version d30_hwmon          # installed file
cat /sys/module/d30_hwmon/version    # currently running
journalctl -k -b --no-pager | grep d30_hwmon
for h in /sys/class/hwmon/hwmon*; do
    [ "$(cat "$h/name")" = d30_hwmon ] || continue
    grep -H . "$h"/*_input "$h"/temp*_raw_low
    if [ -r "$h/intrusion0_alarm" ]; then cat "$h/intrusion0_alarm"; fi
done
sensors d30_hwmon-virtual-0           # optional
```

## Remove only 1.5.1

Run `./uninstall.sh` as root from the same trusted release. This deliberately
removes **1.5.1 for all kernels**. It unloads only an active 1.5.1. It leaves
other versions and their sources intact. Custom boot content is preserved.
Another installed version retains the shared boot file. An added or built
registration alone does not require that file. Removal does not reinstall
1.5. If 1.5 remains registered, a later DKMS autoinstall can select it again.
A repeated removal with
no registration or source leaves boot files alone. Unregistered residual
source requires inspection and manual cleanup. On failure check every affected kernel.
A partial removal can leave the module unloaded. Source is retained on DKMS
or depmod failure. Refresh any failed kernel index explicitly before retry.

## Development and release gates

Run from the repository root with Bash and Python 3.10+ without privileges.

```bash
for f in *.sh tests/*.sh dkms.conf; do bash -n "$f" || exit 1; done
shellcheck -x -s bash -S warning install.sh uninstall.sh
shellcheck -s bash -S warning -e SC2034 lifecycle.sh tests/mock.sh
shellcheck -s bash -S warning -e SC2034,SC2154 dkms.conf
python3 tests/driver.py
python3 tests/lifecycle.py
```

The tests check source contracts and synthetic values and run rewritten
temporary script copies with mock system commands. CI requires ShellCheck and builds against
Ubuntu generic headers with W=1. A local compile-only check on prepared Linux
headers is `make -C "/lib/modules/$(uname -r)/build" M="$PWD" W=1 modules`.

- [x] Independent review, ShellCheck, 80 lifecycle cases, driver checks and generic build.
- [x] Real DKMS on three Debian kernels with a harmless synthetic module, including
      byte-identical rollback, kernel hooks and preservation of other installations.
- [x] Exact PVE build, physical D30 upgrade, repeat install and reboot with all 18 channels.
- [x] Owner approved GPL-2.0-only licensing, tagging and publication.

The [audit record](docs/audits/v1.5.1.md) documents the evidence and limits.
Forced rollback on the D30, a future Proxmox kernel upgrade and extended
reliability testing remain untested.

## License

The owner licenses project material within their authority under the
[GNU General Public License version 2 only](LICENSE) (`GPL-2.0-only`).
Applicable third-party notices and terms remain in effect.

Licensing is recorded at repository level. The v1.5.1 installer and
uninstaller compare managed DKMS sources byte for byte. Adding SPDX headers
to `d30_hwmon.c`, `Makefile` or `dkms.conf` would cause a mismatch with
existing v1.5.1 installations. Header changes are deferred to preserve
compatibility with the validated deployment.

See [Українська інструкція](QUICKSTART_UA.md) and [change history](CHANGELOG.md).
