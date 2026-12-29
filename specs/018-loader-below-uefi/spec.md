# Feature Specification: The GlassineOS loader on a device without UEFI

**Feature branch:** `tolino-loader`
**Created:** 2026-12-29 · **Status:** stage 1 shown on the device from memory; stage 2 shown in QEMU (SC-001); nothing installed
**Builds on:** [010-uefi-deployments](../010-uefi-deployments/spec.md) (the loader's
decisions), [011-boot-splash](../011-boot-splash/spec.md),
[012-device-boot-partition](../012-device-boot-partition/spec.md) (a parent bootloader),
[016-numbered-boot-slots](../016-numbered-boot-slots/spec.md) (this device today)

## Summary

The Tolino Vision 3 HD starts the GlassineOS loader, as the Note Air and PCs do. The maker's
bootloader stays and starts our loader from the first partition, where the kernel is today.
The loader picks the kernel, shows the start picture, offers the start menu, and returns to
the previous kernel by itself when a new one hangs.

The maker's bootloader can't start a UEFI program. A small build of U-Boot (the **base
layer**) sits in front of the loader and gives it UEFI. The loader is the same program as on
the other devices, built for a 32-bit processor.

## What is known, and what isn't

- Read in the published source of the maker's bootloader: it copies the start image to the
  address the image names and jumps there. It doesn't check that it is a Linux kernel.
- Official U-Boot (2027.01) builds for this processor with UEFI: about 420 KB.
- Shown on the device on 2026-12-29, from memory: U-Boot (2026.10) starts behind the maker's
  bootloader and reads the partition table; the loader, built for 32-bit ARM, reads its
  record, checks the kernel set and starts it through UEFI; the installed system comes up.
  A program that hangs is ended by the watchdog, after 60 s in the trial.
- The memory controller is set up for 1 GiB where 512 MiB are there: the base layer takes the
  size from the device's description.
- The loader took 2.8 s there: 2.0 s waiting for a key, which this device doesn't have, and
  0.7 s checking the kernel.
- **Not known:** the start from storage instead of memory, and the whole time against today.
- Neither official U-Boot nor barebox was found to have a driver for this e-ink controller.

## User scenarios

### Scenario 1 – A normal start (P1)
**When** the device is switched on, **then** the GlassineOS mark replaces the old picture
while the system starts, and the kept kernel starts without any input.

### Scenario 2 – A new kernel hangs (P1)
**Given** an update with a new kernel, **when** that kernel hangs at any point, its first
instruction included, **then** the device restarts by itself and starts the previous kernel.
Nobody has to hold the power button.

### Scenario 3 – Waking from hibernation (P1)
**When** the device resumes, **then** the last screen stays until the session is back. No
mark and no menu appear, and the kernel that hibernated is the one that starts.

### Scenario 4 – The start menu (P2)
**When** the person asks for it, or the last starts failed, **then** a menu offers the
current system, the previous one, the previous kernel, and the maker's bootloader mode.

### Scenario 5 – A new loader (P1)
**Given** an update with a new loader, **then** it runs once from the second partition and is
written to the first only after a healthy start. A loader that fails its trial leaves the
installed one in place.

### Edge cases
- The power goes while a kernel is written: the loader and the other kernel are untouched.
- The power goes while the loader is written to the first partition: the device can't start
  by itself; the way back is bootloader mode and a computer, as in 016.
- The loader can't draw, or a drawing never finishes: the system still starts.

## Requirements

### Layout
- **FR-001**: A boot partition holds the base layer with the loader at its start, and behind it
  an area with the loader record and two kernel sets, laid out as on a PC
  ([docs/boot-partition.md](../../docs/boot-partition.md), "A FAT area behind a base layer").
- **FR-002**: The second partition can hold the whole of it too. The first installation and
  every later change of the base layer or the loader is written there, started once, and
  written to the first partition only after a healthy start. A new kernel alone is written to
  the area of the first partition.
- **FR-003**: The partition table doesn't change, and nothing below sector 38912 is ever
  written. The base layer refuses every write outside the area it shows the loader. The maker's bootloader is never replaced.

### The base layer
- **FR-004**: It provides UEFI, the storage, the time, the watchdog and, from stage 3, the
  screen. It has no network, no command prompt and no stored settings.
- **FR-005**: It changes no voltage and writes no permanent memory of any chip.
- **FR-006**: It is pinned to an official U-Boot release, with our changes as patches in a
  repository of ours.

### Starting
- **FR-007**: The loader decides as 010 says: record, count of failed starts, trial once,
  previous kernel. It has no decision logic of its own for this device.
- **FR-008**: The watchdog runs from the base layer on, through the kernel's start, until the
  system takes it over. Its time is longer than the slowest start measured.
- **FR-008a**: No key is waited for on a device without one.
- **FR-009**: Each kernel set carries its own hardware description (device tree).
- **FR-010**: When neither kernel starts, the device goes to the maker's bootloader mode.

### The screen
- **FR-011**: The panel's drive data and voltage come from the unit itself. No repository or
  image contains them.
- **FR-012**: A start that resumes from hibernation draws nothing.
- **FR-013**: After a drawing that didn't finish, the next start draws nothing.

## Stages

Each stage ends with a result on the device, and the next begins only after it.

1. **From memory, nothing written:** the base layer starts, reads the storage, starts the
   loader, and the loader starts the installed kernel. Time measured.
2. **Installed without a picture:** kernel choice, watchdog, return from a hang, updates.
   First tried from the second partition.
3. **The start picture.**
4. **The start menu**, with touch.

## Success criteria

- **SC-001**: In an emulated 32-bit machine: a normal start, a trial kept, a trial that hangs
  and falls back without help, and a power cut at every write.
- **SC-002**: On the device: a kernel that hangs at its first instruction is followed by the
  previous kernel, with no one touching the device.
- **SC-003**: On the device: hibernation and resume work as before.
- **SC-004**: From switching on to the desktop takes at most 2 seconds longer than today.

## Not part of this

- Replacing the maker's bootloader.
- Other Tolino or Kobo models.
