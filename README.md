# GlassineOS/boot

Boot initramfs and kernel update tools for devices whose bootloader boots Android
boot images and offers two boot slots: a default slot it boots normally and a test
slot it boots once when asked. A new kernel is always tried in the test slot first
and only becomes the default after a healthy boot, so a package upgrade cannot leave
the device unbootable.

Everything specific to one device lives in a board configuration
(`conf/board.conf.example`), which the device package ships.

It also assembles the root file system from deployments (a read-only btrfs base plus
the deployment's layers on userdata) and manages them with `glassine-deploy`:

- [docs/deployments.md](docs/deployments.md): on-disk format, state, `glassine-deploy`
  interface, porcelain and exit codes (the owning reference)
- [docs/boot.md](docs/boot.md): the initramfs's root layouts and the hibernation step
- [docs/boot-partition.md](docs/boot-partition.md): a UEFI PC's boot partition: its
  layout, the loader record, a kernel set, the splash store (agreed; the kernel side of
  `glassine-bootimg` built)
- [docs/testing.md](docs/testing.md): what the host tests prove and what is proven on
  hardware
- [specs/001-deployments/spec.md](specs/001-deployments/spec.md): requirements and
  acceptance scenarios; [specs/009-first-start/spec.md](specs/009-first-start/spec.md):
  the first start of an installed system

## Contents

| Path | What |
|---|---|
| `initramfs/init`, `build-initramfs.sh` | the boot initramfs and its reproducible build (arm64, armv7, x86-64) |
| `sbin/glassine-bootimg` | stages, tests, promotes and rolls back kernels |
| `lib/glassine-bootimg-pack` | packs a header-v0 Android boot image from the board config |
| `openrc/glassine-bootimg-promote` | gives the verdict on a test boot |
| `sbin/glassine-reboot-clean`, `openrc/glassine-reboot-reason`, `src/glassine-reboot.c` | an orderly reboot with a reboot reason (the way into the recovery and the test slot): init runs the shutdown, its last service (shutdown runlevel) reboots with the reason. `menu` and, where the board keeps a loader record, `recovery` are requests in the loader record instead (`glassine-loader-mark request`, then a plain reboot; docs/boot-partition.md "Keys") |
| `sbin/reboot` | `reboot <reason>` (`reboot bootloader`, `reboot recovery`, `reboot menu`): busybox reboot drops the reason, this one hands it to glassine-reboot-clean; without a reason it is busybox reboot. Both leave the shutdown record (`/run/glassine/shutdown`, `next=`: [deployments.md](docs/deployments.md#runtime-directory-runglassine)) for the shell's shutdown screen |
| `sbin/poweroff`, `sbin/halt` | busybox poweroff and halt, after the shutdown record `next=poweroff` |
| `sbin/glassine-splash-store` | the splash store's one-time override (specs/011): "leave the screen", an image, or none, on the raw or the FAT boot partition ([boot.md](docs/boot.md#the-splash-store)) |
| `src/glassine-slot.c` | the bootloader slot (A/B) state: status, set-active, mark-successful ([boot.md](docs/boot.md#slots)) |
| `conf/board.conf.example` | every board key, documented |
| `sbin/glassine-deploy`, `lib/glassine-state.sh` | root deployments and their recovery interface (`status`, `list`, `select`, `rollback`, `hibernate-invalidate`, `reset`, `stage`, `receive`, `bases`, `packages`, `switch`, `accept`), and `init`, which lays out an empty btrfs pool for an image builder; the shared state and hibernate-guard helpers |
| `sbin/glassine` | the root lock (`status`, `unlock`, `lock`) and the apk wrapper (`glassine apk`, installed as `/usr/sbin/apk`): a package change gets `/` writable for its run only |
| `lib/glassine-accounts.sh` | the account merge of a switch (busybox awk): users, groups, passwords, memberships carried by name onto a new base; carried files follow renumbered IDs |
| `lib/glassine-root.sh` | assembling a deployment's root: btrfs base + build layer + live upper (overlayfs), `/` read-only with writable `/etc`, `/var`, `/usr/local`, `/opt`; the interim try counter; the initramfs boot steps for `ROOT_LAYOUT=deployments` (hibernation resume or invalidate, pick + assemble with fallbacks, mounts carried to `/run/glassine/`) |
| `sbin/glassine-first-start`, `openrc/glassine-first-start` | the first start of an installed system: with the install marker that `glassine-deploy init --install-marker` puts in the pool image, a bare boot grows the system partition, formats userdata, selects the first deployment and reboots into it; nothing without the marker ([deployments.md](docs/deployments.md#the-first-start)) |
| `sbin/glassine-switch-hook`, `openrc/glassine-switch` | the shutdown switch: a staged deployment is carried and selected at a shutdown the user started (`--user-shutdown` from the power menu) with the charger or enough battery; a service of the OpenRC shutdown runlevel |
| `openrc/glassine-mount-ro` | userdata and the system partition read-only at power-off, after OpenRC's `mount-ro` (which no longer sees them): no journal replay at the next boot; a service of the OpenRC shutdown runlevel; before that, where the shell left `/run/glassine/screen-keep`, the override "leave the screen" (`glassine-splash-store`), so the shutdown screen stays through the next start |
| `conf/deploy.conf.example` | where the system partition and userdata are |
| `sbin/glassine-devmode`, `openrc/glassine-devmode`, `networkmanager/60-glassine-devmode` | developer access to the booted system over USB and Wi-Fi, with keys only, when it is switched on (below) |
| `sbin/glassine-device-seed`, `openrc/glassine-device-seed`, `lib/glassine-device.sh` | device data: the files a device takes from its own partitions (its package's `/usr/share/glassine/device-data.list`), copied once into a verified seed on the board's `DEVICE_PART` and bound read-only on `/run/glassine/device`; the initramfs step and the seed service ([kernel-artifacts.md](docs/kernel-artifacts.md#device-data-files-from-the-device-itself)) |
| `test/` | host tests in an Alpine container |

## Boot roles

The same initramfs runs in both slots. The board's `DEFAULT_ROLE_MATCH` (a pattern
on the kernel command line) tells the two apart.

- **Default role** (a normal boot): checks the root file system (`ROOT_PART`,
  `ROOT_FSTYPE`), mounts it read-write and starts its init. The previous boot's
  kernel log (pstore) is saved to `/var/log/pstore/`. The hardware watchdog stays
  armed, so a hung kernel resets the device.
- **Test role** (a one-shot boot of the test slot): when the image is the one
  `glassine-bootimg` staged, it runs the default boot as that image's test.
  Otherwise it runs the default boot too, and reboots to the default slot if that
  fails.

## Kernel updates

```
apk upgrade ──► glassine-bootimg install KVER ──► test slot      (default slot untouched)
reboot-test ──► test boot ──► glassine-bootimg-promote ──► healthy? ──► copy to default slot
                                                       └─► no / hang ──► old kernel stays
```

A board with no spare slot uses the block-list hand-off instead of a test slot
([docs/blocklist.md](docs/blocklist.md)); no board sets it yet.

1. The kernel package runs `glassine-bootimg install KVER`. It builds the boot image
   from the board's `KERNEL`, `DTB`, `INITRAMFS` and `CMDLINE`, writes it to the test
   slot and reads it back.
2. The user reboots into it with `glassine-bootimg reboot-test`. Nothing reboots on
   its own.
3. Late in that boot, `glassine-bootimg-promote` checks its health: at least 90 s of
   uptime, the root file system read-write, no crashed services, and every executable
   in `/etc/glassine-bootimg/health.d/` (60 s timeout each). If all pass, the tested
   bytes are copied to the default slot and read back.
4. A failed or hung test boot leaves the default slot alone. The next boot is the
   old kernel, and the image is marked failed. There are no automatic retries.

Other commands: `status` (one line for settings apps), `retry`, `rollback` (the
default slot back to the image before the last promote, when there was room to keep
it). A kernel that arrives during a test boot is staged after the verdict.

In the deployments layout (`ROOT_LAYOUT=deployments`), the records live on the system
partition and the image is packed from `modules/<release>/` and `boot/` there; only the
hand-off to the bootloader (`HANDOFF`) differs per board. The commands there are
`install`, `status` (`format=1`), `cancel`, `reboot-test`, `retry`, `accept`,
`rollback` and `promote` (the trial's verdict, and finishing a cut default-slot write).
See
[docs/kernel-artifacts.md](docs/kernel-artifacts.md). A device without UEFI that keeps a FAT
area behind a base layer (`HANDOFF=uefi` with `BOOT_OFFSET`) also has `bootarea make` and
`bootarea base`, which make that area and write the base image, and `recovery install DIR`,
which puts the recovery image into it or updates it
([docs/boot-partition.md](docs/boot-partition.md#a-fat-area-behind-a-base-layer)).

Packages can hook in at `/etc/glassine-bootimg/post-promote.d/` and `post-fail.d/`.
Each hook gets `KEEP` (the kernel versions whose modules must stay) as environment
and arguments, which is how a kernel package cleans up old modules safely.

## Board configuration

`/etc/glassine-bootimg/board.conf` holds the partitions, role detection, reboot
reason, image header fields and kernel command line. `glassine-bootimg-pack` copies
it into every boot image (`/etc/glassine-boot/board.conf`), so the initramfs and the
tools always agree. The initramfs package itself stays board-independent.

## Installing

An installer writes three things: the kernel's boot image, and to the system partition
a pool image that an image builder made with `glassine-deploy init --install-marker`
(then the base and the kernel's modules received into it). Userdata is not the
installer's: the first boot finds no deployment and boots bare, and the first start
(`glassine-first-start`, a service of the booted system's `boot` runlevel) grows the
system partition, formats userdata, selects the first deployment and reboots into it.
The base needs btrfs-progs and e2fsprogs for that. See
[docs/deployments.md](docs/deployments.md#the-first-start).

## Developer mode

`glassine.devmode=usb` on the kernel command line turns on USB networking at the
board's `DEVMODE_ADDR`, with a root shell (telnet, no password) and HTTP endpoints
that let a host drive test boots. **Anyone with a USB cable gets root**, so it is
off by default and only for development. A board config for end users must never
put it in `CMDLINE`. Without it, nothing listens on USB.

Developer access to the **booted** system is separate from that and takes keys only
(`glassine-devmode`, an OpenRC service of the default runlevel;
[specs/017](specs/017-developer-access-switch/spec.md)). It has two switches, both off in
every image:

- **USB** (`glassine-devmode usb on|off`, or the word above for one image): the USB network
  at `DEVMODE_ADDR` (an NCM gadget), addresses from `DEVMODE_DHCP_START`–`DEVMODE_DHCP_END`,
  and an OpenSSH server listening only on `DEVMODE_ADDR`.
- **Wi-Fi** (`glassine-devmode wifi on|off`): an OpenSSH server listening only on the
  device's address in the network it was turned on in, until the next start (`wifi keep on`:
  across starts). `wifi here` approves another network. An open network can't be approved. A
  NetworkManager dispatcher script (`60-glassine-devmode`) makes it follow the network.

Both let in root with a key from the developer folder, and nothing else: no passwords. A new
computer is allowed on the device: `glassine-devmode pair`, then connect; `state` shows the
computer's fingerprint and address, and `allow FINGERPRINT` lets that connection through. Compare
the fingerprint with the computer's (`ssh-keygen -lf ~/.ssh/id_ed25519.pub`). `keys` lists the
approved computers, `remove FINGERPRINT` removes one and ends the open connections. In
GlassineOS/shell, Settings > About > Developer access does all of this.
**An approved computer has full control of the device and everything on it.**

The developer folder is `devmode/` under the userdata prefix (`root:root`, `0700`, kept by every
reset): `authorized_keys`, the switches, the approved networks and the host key, which is made on
the first start. An administrator or the recovery can put `authorized_keys` there, too. A bare
boot has no developer folder, so no SSH; the initramfs's shell above stays the way in. The booted
system reads the board keys from `/etc/glassine-bootimg/board.conf`, which the image builder
installs, and needs `openssh-server` (OpenSSH, because its server takes the keys file, the host
keys and the listen address from its configuration; dropbear reads `authorized_keys` only from the
user's home) and `busybox-extras` (the address server). The service starts it in the background:
the USB device controller can appear only after the device manager's coldplug (its PHY waits for
regulators a module provides), so it waits for one, up to 90 s (`GLASSINE_DEVMODE_UDC_WAIT`), and
tells NetworkManager, when it runs, to leave the USB interface alone. Its messages go to the
kernel log. `glassine-devmode status` says what runs. With nothing switched on it starts no USB
function, address server or SSH server.

In developer mode, image builders can extend the initramfs with hooks
(`build-initramfs.sh --hook FILE --extra DIR`). The hooks register for three stages:
`pre-switch-root`, `endpoints` and `wait`. The interface is documented at the top of
`initramfs/init`.

## Supporting a new device

1. Write its `board.conf`, starting from `conf/board.conf.example`. Take the header
   fields from a boot image the device's bootloader is known to boot.
2. Ship it in a device package, together with any device-specific `health.d`
   checks.
3. Make sure the bootloader boots the test slot once on the board's
   `TEST_REBOOT_REASON`, and boots the default slot otherwise.

## Building and testing

```
make && make DESTDIR=… install    # tools (needs a C compiler + linux-headers)
make initramfs                    # inside an Alpine of the target architecture, see build-initramfs.sh
sh build-boot-modules.sh MODDIR OUT.cpio.gz   # a kernel's boot modules, appended to the initramfs (docs/boot.md)
make check                        # host tests (Docker)
```

CI runs the host tests, builds the initramfs twice to prove it reproducible, runs
shellcheck, and checks that no board-specific names appear outside the example board
config.

## License

GPL-2.0-or-later (`LICENSE`).
