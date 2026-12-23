# Feature Specification: System updates on the device

**Feature branch:** `spec-base-updates`
**Created:** 2026-12-11 · **Status:** spec, approved 2026-12-11 (key on GitHub, default automatic, any restart applies); built for the generic PC and the Note Air (kernel sets in the channel: not yet)
**Builds on:** [001-deployments](../001-deployments/spec.md),
[004-kernel-records](../004-kernel-records/spec.md),
[013-soft-restart](../013-soft-restart/spec.md) · **Interfaces:**
[docs/deployments.md](../../docs/deployments.md) (`glassine-deploy receive`, `stage`,
`restart`, unused bases, room), GlassineOS/images `docs/artifacts.md` (base ids, full
and incremental streams, the build record, published PC releases) · **Decisions:** docs
[0010](https://github.com/GlassineOS/docs/blob/main/docs/decisions/0010-root-and-deployments.md)
("a stream is downloaded completely and its signature checked before it is applied"),
[0013](https://github.com/GlassineOS/docs/blob/main/docs/decisions/0013-images-from-dockerfile-stages.md)

## Summary

A device updates its system by itself. It learns from a published, signed **channel**
which base is the newest for its target, downloads what leads from the base it runs to
that one, checks it, and stages the update. The person restarts when it suits them, or
the next restart does it; the old system stays as the rollback.

What travels is what the build already makes: a base's **full stream** and its
**delta** against the base before it (btrfs send streams, images `docs/artifacts.md`).
A device that runs the previous base downloads one delta, a few MB. A device further
behind downloads the deltas one after another. A device whose base is no longer in the
chain, or that has no base yet, downloads the newest full stream.

The device side applies nothing that isn't verified, never touches the running system,
and never leaves a half-received base: every step either ends in a staged update or
leaves the device as it was, with the download kept for the next try where that saves
work.

Packages (`apk`) and Flatpaks update on their own paths and are not part of this spec.

## Terms

| Term | Meaning |
|---|---|
| target | what a base is built for, as images names it (`uefi-pc`, a device's own target, …); a base records its target in a file of its own (`/usr/share/glassine/target`, written by the build), so a device reads it from the base it runs |
| channel | the published list of a target's bases, newest first, and how to get each: one file per target and channel name (`stable` for now) |
| chain | the bases in a channel joined by their deltas: each entry names its parent and the delta from it |
| step | one delta in the chain, from a base to the next one |
| update path | what a device downloads to reach the newest base: the steps from its current base, or the newest full stream |
| publisher | the CI job of GlassineOS/images that adds a tested base to a channel |
| channel key | the key that signs a channel; its public half is in every base |

## User scenarios

### Scenario 1 – An update arrives and is applied at the next restart (P1)

**Given** a device on base A, with a network, and a channel whose newest base is B with
a delta from A,
**When** the update check runs,
**Then** the device downloads the delta A→B, checks it, receives B, stages an update onto
B with the person's packages replayed, and says so ("Update ready – restart to update").
The next restart, the person's or the one offered, starts B; A stays as the previous
deployment.

### Scenario 2 – A device several releases behind (P1)

**Given** a device on base A and a channel A → B → C → D,
**Then** the device downloads the deltas A→B, B→C and C→D, receives them in order, and
stages D only. The intermediate bases are unused afterwards and go with the next
clean-up of unused bases.

### Scenario 3 – Off the chain (P1)

**Given** a device whose base is not in the channel (too old, or a local build),
**Then** it downloads the newest full stream and stages that. It says beforehand how much
it will download when that is more than the setting allows on the current network (see
FR-013).

### Scenario 4 – Nothing new (P1)

The check finds the newest base already received (staged or current): it does nothing
and says "Up to date", with the time of the check.

### Scenario 5 – A broken or forged download (P1)

A channel whose signature doesn't verify, a stream whose sha256 differs from the
channel's, or a stream that `receive` refuses: nothing is staged, the partial base is
deleted, the device stays as it was, and the check reports which file failed. A channel
that is older than the one the device last accepted (a replayed channel) is refused the
same way.

### Scenario 6 – Interrupted (P2)

The network drops, the battery runs low, or the device suspends during a download: the
download resumes at the next check from where it stopped, if the file on the server
is still the same (same sha256 in the channel); otherwise it starts again. A receive
that is interrupted leaves no base behind.

### Scenario 7 – No room (P2)

The system partition or userdata lacks the room for the update path: the device first
frees what the clean-up rules allow (unused bases, old kept deployments; deployments.md
"Room") and what [015](../015-update-room/spec.md) lets an update give up, then retries; if it still lacks room, it reports how much is missing and stages
nothing.

### Scenario 8 – Rollback after an update (P1)

Unchanged from 001: the previous deployment stays, and a failed start falls back to it.
An update this spec staged is an ordinary `stage` and behaves like one.

### Scenario 9 – The kernel (P3)

A channel entry may name the kernel set its base was tested with. A device that takes
kernel updates through its hand-off (004) receives the set (modules stream, and the
boot parts where the target has them) and installs it as a trial through the hand-off.
A device whose kernel doesn't cover what the new base needs (feature table, exit 8)
stages the base only once that kernel has been accepted: the base is received, nothing is
staged, the result is `waiting` (reason `kernel`), and the next run stages it without
downloading again once a kernel that covers it has been accepted (a trial through the
hand-off, 004). Until the channel carries kernel sets, a device gets a new kernel by the
way it gets one today.

### Scenario 10 – No updates are published for this device (P1)

**Given** a device whose base carries no target marker (it was built before the marker
existed), or whose target has no channel published (the server answers 404),
**When** the update check runs, from the job, Settings or the command line,
**Then** it says "No updates are published for this device yet", ends with its own exit
code (11, not an error code), writes the result `unavailable` for Settings, and changes
nothing; the file or URL it looked for is in the log, not in the words. The periodic job
treats it as a finished check and asks again after the usual interval. A device on such a
base joins the channel by receiving one base that carries the marker and the channel key
(a manual `receive` and `stage` of the first published base, once); from then on it updates
by itself.

## Requirements

### The channel (published)

- **FR-001** A channel is one JSON file per target and channel name, at a fixed URL
  that doesn't change between releases, with a detached signature beside it.
- **FR-002** It holds: `format` (1), `target`, `channel`, `serial` (an integer that grows
  with every publication), `published` (UTC time), and `bases`: newest first, each with
  `base` (the base id), `uuid` (the received UUID its streams give), `parent` (the base
  id or empty), `delta` (URL, size, sha256, or absent), `full` (URL, size, sha256, or
  absent), and optionally `kernel` (the kernel set's records and their URLs, sizes,
  sha256).
- **FR-003** The newest base always has a full stream. Older entries keep their delta;
  their full stream may be gone. Entries are kept for at least 12 publications or 6
  months, whichever is longer, so a device that was off for that long still updates by
  deltas.
- **FR-004** Only the channel is signed. Every stream is bound to it by its sha256.
- **FR-005** The publisher adds a base only after the same tests that gate a published
  PC release today (the base boots as a deployment in QEMU; for a device target, its
  own gate: the Note Air's base can't boot in QEMU whole, its kernel, panel and radios are
  the device's, so it is published after its own build and validation, the QEMU boot test of
  the shared stages and the first-start test with the Note Air's device facts all passed in
  the same run, and the publication is approved by a person who has tried the base on the
  device). A delta is made against the previous entry's base exactly (its received
  UUID), so the publisher first obtains that base from its published full stream or its
  chain, never from a rebuild.
- **FR-006** Streams are published as assets of GitHub Releases of GlassineOS/images
  (public, readable without a login). Releases are immutable: an asset is never replaced
  or deleted; the newest base's full stream is the only asset of a release of its own,
  which is deleted whole when a newer base takes over, and a base's delta is in the base's
  release. The channel is two files in a git branch served by GitHub Pages (immutable
  releases can't hold a file that changes), at the fixed URL
  `https://glassineos.github.io/images/channel/<target>/<channel>/channel.json` with
  `channel.json.minisig` beside it; both are replaced in one commit.

### The device

- **FR-010** `glassine-deploy update [--check] [--porcelain] [--yes]`: `--check` reads the
  channel and reports the update path (bases, total size, full or deltas) and writes
  nothing; without it, it downloads, verifies, receives and stages. Exit codes as the
  other commands: 0 staged or up to date (said which), 1 error, 5 not enough room, 6
  busy, 7 the replay needs a decision, 8 the kernel doesn't cover the new base; and two
  new codes, 10, a refused download (signature, serial, size, sha256 or `receive`), and 11, no
  updates are published for this device (no target marker in the base, or no channel for its
  target): not an error, said in plain words (scenario 10).
- **FR-011** Verification before use: the channel's signature with the channel key in
  the running base; its `serial` not lower than the last accepted (kept in the
  deployment state); each stream's size and sha256 against the channel before
  `receive` reads it.
- **FR-012** The device finds itself in the chain by its current base's received UUID,
  not its name (images artifacts.md: base ids are opaque).
- **FR-013** Downloads go to userdata (a directory under the deployment state), resumable
  by HTTP range. A metered network or a battery below 30 % and not charging: the check
  runs, the download waits, unless the person starts it. The added packages a staging
  would download count as one.
- **FR-014** Steps are received in order, each verified first. A step that fails leaves
  the bases received before it (they are valid bases) and stages nothing.
- **FR-015** Staging is `stage BASE` with the person's packages replayed, as today. A
  replay that would downgrade or drop a package the person added asks, as `stage` does
  today; an unattended run stages nothing then and reports it.
- **FR-016** One update runs at a time (the state lock). An update while one is staged
  replaces the staged one only if the new base is newer. A staged update that is dropped
  is declined for the automatic job until a newer base is published or a person installs it.
- **FR-017** Received but unused bases go with the clean-up of unused bases, as today.

### Running it

- **FR-020** An update check runs every 6 hours with a network, and at the first network
  after a start. A setting chooses: **automatic** (download and stage; apply at the next
  restart), **notify** (check, and say an update is there; download on request), or
  **off**. Default: automatic.
- **FR-021** The device never restarts by itself. Any restart starts a staged update,
  whoever asks for it (the power menu, a soft restart, a cold start); "Restart to
  update" in the notification and in Settings only offers one (soft where 013 allows).
  A person who doesn't want the update drops the staged one in Settings first.
- **FR-022** Settings shows the current base and its date, the result of the last check,
  the update path and its size, a button to check now, and the staged update with
  "Restart to update" and a way to drop it ("Don't install"); the automatic job then leaves that update alone. So it does after
  the person went back to the previous deployment (`rollback`): the update gone back from
  is only installed again when a person asks for it.

### Keys

- **FR-030** The channel key's private half exists only in the publisher's protected
  environment; the public half is in every base, at a fixed path. A base may carry more
  than one public key, so a new key can be introduced one release before the old one
  stops signing.

## Success criteria

- **SC-001** A device one release behind updates by downloading less than 1 % of a full
  stream's size, typically a few MB.
- **SC-002** In QEMU: update by one delta, by a chain of three, by the full stream from
  off the chain; an interrupted download resumes; a tampered channel, a tampered stream,
  a replayed older channel and a stream that `receive` refuses each leave the device as
  it was.
- **SC-003** On the Note Air and a PC: an automatic update staged in the background,
  applied by "Restart to update", rolled back by `glassine-deploy rollback`.
- **SC-004** A device that was off for six months reaches the newest base by deltas.

## Out of scope

- Package and Flatpak updates (their own paths).
- Recovery updates.
- More than one channel per target beyond `stable` (the format allows it).
- Peer-to-peer or local-network distribution.
