# Feature Specification: Developer access as a switch, over USB and Wi-Fi

**Feature branch:** `devmode-switch`
**Created:** 2026-12-28 · **Status:** draft
**Builds on:** [006](../006-device-data-storage-access/spec.md) (FR-021–FR-025: the developer
folder, SSH over USB) · **Used by:** GlassineOS/shell `specs/030-developer-access` (the page)
**Input:** The owner: "what would it take to make dev mode toggleable in settings, perhaps together
with a wireless counterpart ("wifi debugging")?"

## Summary

Until now the booted system gives SSH over USB only when its boot image was built with
`glassine.devmode=usb`, to keys somebody copied onto the device. `glassine-devmode` gets two
switches, USB and Wi-Fi, which act at once, and a way to approve a computer on the device from its
first connection. The initramfs's developer mode (a shell without a password) is untouched and no
switch turns it on.

## User scenarios

### Scenario 1 – Over USB (P1)

**Given** an image without `glassine.devmode`, **when** an administrator turns USB on, **then** the
USB network and its SSH server start at once, and again on every start until USB is turned off.

### Scenario 2 – Over Wi-Fi (P1)

**Given** a device on a protected Wi-Fi network, **when** an administrator turns Wi-Fi on, **then**
an SSH server listens on the device's address in that network and nowhere else, follows the address
when it changes, stops on any other network, and is off after a restart unless it was told to stay.

### Scenario 3 – A new computer (P1)

**Given** access is on and the device is waiting for a computer, **when** a computer connects with a
key the device doesn't know, **then** its fingerprint and address can be read on the device; once
allowed there, that same connection goes through; denied, or not answered, it is refused.

### Scenario 4 – Taking it back (P1)

**When** a computer is removed or a switch is turned off, **then** open connections end at once.

## Requirements

- **FR-001**: The switches are files in the developer folder (006 FR-021): `usb`, `wifi`, and the
  approved networks in `networks`. No reset touches them. `glassine.devmode=usb` keeps its meaning
  (006 FR-022).
- **FR-002**: `glassine-devmode usb on|off` acts at once and is kept across starts. A board without
  `DEVMODE_ADDR` has no USB access; `state` says `usb=none`.
- **FR-003**: `glassine-devmode wifi on` approves the network the device is on, and no other, and
  lasts until the next start; `wifi keep on` keeps it across starts; `wifi here` approves one more
  network; `wifi off` ends it and forgets the networks.
- **FR-004**: The Wi-Fi server listens on the device's IPv4 address in an approved network only.
  A network is known by its NetworkManager connection. An open network, or one whose protection
  doesn't prove which network it is (WEP, OWE), is never approved: anyone can imitate it.
- **FR-005**: It follows NetworkManager's events (a dispatcher script): another address, another
  network, no network.
- **FR-006**: Both servers accept keys from the developer folder only, for root only, never a
  password, with the same host key.
- **FR-007**: `glassine-devmode pair` waits for new computers for two minutes (called again, longer);
  `pair off` ends it. Only then is an unknown key noted, five at most, and its connection held for up
  to a minute for an answer: `allow FINGERPRINT` or `deny FINGERPRINT`. At any other time an unknown
  key is refused at once and leaves nothing behind.
- **FR-008**: `keys` lists the approved computers, `remove FINGERPRINT` removes one. Removing one and
  turning a switch off end the open connections (removing: all of them, as which key opened a
  connection isn't recorded).
- **FR-009**: `state` prints it all for a program, a `key=value` or a `computer`/`offer` line each.
  `/run/glassine/devmode`, which everyone can read, holds the words `usb` and `wifi` while that server
  listens.
- **FR-010**: Bare boots have no developer folder and so none of this (006 FR-023).
- **FR-011**: Who may use the switches is decided by the caller. The tool itself needs root.

## Safety

- Approved computers have root on the device, and `/data` may not be encrypted: full access to
  everything on it. Both switches are off in every image.
- Someone on the same network can make their fingerprint appear while the device waits for a
  computer. The person compares it with the one the computer shows; the page says how.

## Acceptance

- Host test with stand-ins (`test/devmode`): every requirement's states; and with a real OpenSSH server
  and client: approved, denied, unanswered, unknown while not waiting, removed (the open connection
  ends), switched off.
- QEMU test: 006's developer access boots unchanged.
- On the first device, with the person's go: USB from the switch, Wi-Fi from the switch, both after
  sleep and after a restart.

## Out of scope

- Keeping the device awake while a computer is connected.
- IPv6; discovery of the device by name.
