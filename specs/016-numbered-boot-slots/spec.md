# Feature Specification: A device with numbered boot slots

**Feature branch:** `tolino-boot`
**Later:** this device's move to the GlassineOS loader is [018](../018-loader-below-uefi/spec.md)
**Created:** 2026-12-26
**Builds on:** [001-deployments](../001-deployments/spec.md),
[004-kernel-records](../004-kernel-records/spec.md),
[009-first-start](../009-first-start/spec.md),
[014-base-updates](../014-base-updates/spec.md) · **Interfaces:**
[docs/boot.md](../../docs/boot.md), [docs/deployments.md](../../docs/deployments.md),
[docs/kernel-artifacts.md](../../docs/kernel-artifacts.md)

## Summary

A second kind of device, an e-reader (Tolino Vision 3 HD, a 32-bit processor), can be
installed and then updated online like the first one, a new kernel included. Its storage
differs: the partitions have numbers and no names. Its bootloader starts the first partition,
and on request the second one, once. A new kernel is written to the second, started once, and
moved to the first only after it has proven itself; any failure ends with the old kernel
starting again.

What the bootloader does is known from reading its program. **The one-time start of the second
partition has not been shown on the device, and nothing in this feature has run on it.** Until
it has, the device keeps kernel updates switched off.

## Terms

- **Slot**: a partition the bootloader can start. The **default slot** is the first
  partition, the **trial slot** the second.
- **Identity** of a partition: a short value made of the disk's own number and the
  partition's position. The installer writes the same disk number on every unit, so the
  identities are the same on every unit and can be part of the device's description.
- **Protected area**: the start of the storage. It holds the bootloader, the unit's own data
  and the screen's calibration. Nothing can bring it back.

## User scenarios

### Scenario 1 – The installed system starts (P1)

**Given** a device laid out by the installer, with its partitions named by identity in the
device's description,
**When** it starts,
**Then** it starts the system from the system partition and the person's data from the data
partition, and the running system finds both again without help from any other service.

### Scenario 2 – A partition can't be told apart (P1)

**Given** an identity that no partition has, or two have, or that is written wrongly,
**When** the system starts, or a tool needs that partition,
**Then** no partition is taken, the reason is said, and nothing is written.

### Scenario 3 – A new kernel is tried and kept (P1)

**Given** an update that brings a new kernel,
**When** it is installed,
**Then** the trial slot is written and read back, and the default slot is not touched;
**When** the person restarts into the trial and the system is healthy,
**Then** the new kernel is written to the default slot and read back, and later starts use it.

### Scenario 4 – The trial fails (P1)

**Given** a kernel on trial,
**When** it stops during the start, restarts, loses power, or the system it starts is not
healthy,
**Then** the next start is the old kernel, the new one is marked as failed, and it is not
tried again by itself.

### Scenario 5 – A wrong description can't reach the protected area (P1)

**Given** a device description that names, as a slot or as the data partition, something that
starts in the protected area, or the whole disk,
**When** a kernel would be written to that slot, or the first start would format that data
partition,
**Then** it is refused before the first byte, with the reason.

### Scenario 6 – A kernel the bootloader can't take (P1)

**Given** a kernel image whose start parameters are longer than the bootloader takes, hold
characters it can't take, or that is larger than a slot,
**When** it is installed,
**Then** it is refused, and neither slot changes.

### Edge cases

- The power goes while the trial slot is written: the default slot is untouched.
- The power goes while the default slot is written: the default slot can't start. The
  bootloader then needs help from a computer, and whether it offers that by itself is not
  known. The trial slot holds the same kernel, but nothing on the device can ask for it at
  that point. See "Failure and way back".
- A trial kernel that hangs before the system watches the hardware timer: the device stays as
  it is until it is switched off; the next start is the old kernel.
- A restart into the trial slot asked for by hand starts whatever that slot holds, once.

## Requirements

### Finding partitions

- **FR-001**: Wherever the device description or the system's settings name the system
  partition, the data partition or the partition for device data, an identity is accepted in
  place of a name, for both common kinds of partition table.
- **FR-002**: An identity is taken only when it is written in full and exactly one partition
  has it. Otherwise nothing is taken and the reason is said.
- **FR-003**: Finding a partition by identity needs no other service of the running system.
- **FR-004**: A tool or hand-off that can only work with names refuses an identity and says
  so.

### The kernel

- **FR-005**: The system's start image can be built for a 32-bit device.
- **FR-006**: A compressed kernel of the 32-bit kind is accepted, with its hardware
  description attached to it. Its version is read from inside it, whichever of the usual
  three compressions it uses. An image that is incomplete or of another version is refused.
- **FR-007**: The description can limit the start parameters in length and in words. A start
  image over a limit, or with a character the bootloader can't take when a limit is set, is
  refused. The limits count everything the system adds itself.
- **FR-008**: The identities of the partitions are part of the start image's description,
  not of its start parameters.

### The trial

- **FR-009**: The trial and its outcome follow 004: one try, a health check, then the default
  slot.
- **FR-010**: On a device that has no way to tell a trial start from a normal start, a trial
  whose start fails restarts at once instead of switching off. A start that fails before the
  system partition can be read can't know that it is a trial: it switches off, and switching on
  again starts the old kernel.

### Protection

- **FR-011**: The description can give a lowest position on the storage. No slot that starts
  before it, or that is not a partition, is ever written, and the first start formats no such
  data partition. For this device the position is sector 38912. It guards against a wrong
  description where whole partitions are overwritten; ordinary use of the file systems on
  the system and data partitions is not checked against it.
- **FR-012**: Kernel updates write only the two slots the description names, and the two must
  differ.
- **FR-013**: The other devices behave as before.

## Failure and way back

- A failed trial: the next start is the old kernel, without anyone doing anything.
- A cut write of the trial slot: nothing changed for the next start.
- A cut write of the default slot: the trial slot and the data are intact, but the device
  can't start by itself. The way back is writing the default slot again from a computer over
  the cable, through the bootloader's own transfer mode. **This has not been tried on the
  device.** It has to be, and the maintainer has to accept the risk, before kernel updates are
  switched on.

## Success criteria

- **SC-001**: In host tests, every case of Scenarios 2, 5 and 6 is refused with nothing
  written.
- **SC-002**: In host tests, a trial is kept, a failed one leaves the old kernel, and a cut
  write leaves what the scenarios say.
- **SC-003**: In an emulated 32-bit machine with numbered partitions and a stand-in for the
  bootloader, a new kernel is tried and kept, and a failing one falls back.
- **SC-004**: On the device: not done. The one-time start, the start from a separate start
  disk, the restart request, the timer that restarts a hung system, the way back after a cut
  write, and a whole update are all untested there.

## Assumptions

- The installer lays out the partitions, writes the fixed disk number and puts nothing in the
  protected area.
- The kernel can ask the bootloader for the one-time start when it restarts.
- The emulated machine says nothing about the bootloader, the storage chip or the timers of
  the real device.
