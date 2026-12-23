# Feature Specification: Room for an update

**Feature branch:** `update-room`
**Created:** 2026-12-13
**Builds on:** [003-packages](../003-packages/spec.md),
[007-keep-deployments](../007-keep-deployments/spec.md),
[014-base-updates](../014-base-updates/spec.md) · **Interfaces:**
[docs/deployments.md](../../docs/deployments.md), GlassineOS/shell spec 021 (Settings,
System update)

## Summary

A system update puts the person's added packages into a new deployment on the data
partition. This feature keeps that from needing a second full copy of them, and from being
stopped for good by things the system itself keeps:

- An update needs room for what changed and for one step of the work, not for every package
  again: files that stay the same are stored once for all deployments.
- It leaves no downloads behind.
- When the room is still short, the system gives up its own things first: leftovers, then
  the restore point, the latter only when that helps and when it has served its time.
- The person is told before the download when the room is short, how much is missing, and
  afterwards when a restore point was given up. Every failure says its reason in the log.

## Terms

- **Restore point**: the word people read for an earlier deployment they can go back to
  (the previous one, 007): the base, the packages and the settings as they were when it was
  last in use. Their files are not part of it.
- **Own room** of a deployment: what removing it frees. A file another deployment also has
  frees nothing.

## User scenarios

### Scenario 1 – A nearly full device updates (P1)

**Given** a device with 1.5 GB of added packages, of which an update changes few, and less
free space than those packages take,
**When** the update is prepared,
**Then** it is prepared, the new deployment has the same files as one made with plenty of
room, and the running one is unchanged.

### Scenario 2 – Earlier updates left downloads (P1)

**Given** package files an earlier update downloaded and left in a deployment,
**When** an update or the clean-up runs,
**Then** they are gone, and that deployment still starts and works.

### Scenario 3 – The restore point stands in the way (P1)

**Given** too little room after that, a restore point whose removal makes enough, and a
running deployment that has been in use for three days,
**When** the update is prepared,
**Then** the restore point is removed without a question, the update is prepared, and the
person can read that a restore point was removed and from when it was.
**And** while the update is tried, the running deployment is what a failed start goes back
to; once it is accepted, that one is the restore point.

### Scenario 4 – It stays (P1)

**Given** a restore point that is pinned, or in use, or whose removal would not make
enough room, or a running deployment younger than three days,
**When** the room is short,
**Then** the restore point stays, nothing is staged, and the missing amount is reported.

### Scenario 5 – Told before the download (P1)

**Given** too little room even without what Scenarios 2 and 3 would give up,
**When** the device looks for updates,
**Then** the result says about how much is missing, before anything is downloaded.

### Edge cases

- A package's install script changes a file another package brought: the running deployment's
  copy does not change, even when the two were stored once.
- A file the person changed, or a package updated on the running deployment since its
  update: not stored once; the new deployment gets a copy of its own.
- The power goes while an update is prepared: the running deployment is unchanged and starts;
  what was prepared goes at the next clean-up.
- Packages that can't go in in steps: they go in in one go when the room allows that.
- No network: the lists and packages cached on the running deployment do, as before.
- The clock went back: the restore point stays.

## Requirements

### Storing files once

- **FR-001**: A file of an added package that the running deployment's package layer has at
  the same path, with the same content, owner, mode, time and extended attributes, is stored
  once for both. Files in the layer a running system writes to are never stored once.
- **FR-002**: The packages go in in steps of about 100 MB (at least one package), in the
  order the package manager gives, so that the room needed at a time is one step's.
- **FR-003**: A step's downloads are deleted when it is done. Package files that earlier
  updates left in a deployment that is not in use are deleted by the clean-up (007 FR-006).
- **FR-004**: Nothing done while an update is prepared, or by the updated system later,
  writes to a file that is stored once: install scripts and the running system only ever get
  a copy of it.
- **FR-005**: The outcome is the same as putting all packages in at once: the same files,
  owners, modes, attributes and package database. When that doesn't hold, the steps are
  dropped and it is done at once.

### The room

- **FR-006**: The room needed is estimated before the download and before staging: the
  packages changed on the running deployment since its update, a quarter more; the largest
  added package with its download, or a step's size when that is more; and 32 MiB. Before
  the first package goes in it is computed from the package lists.
- **FR-007**: Rules that count what removing a deployment frees (007 FR-006 step 3) count
  its own room.
- **FR-008**: `list` reports each deployment's own room beside its size.
- **FR-009**: When the room is short: first the package files earlier updates left, also the
  running deployment's unless the person keeps a package cache; then FR-010; then exit 5 with
  the amounts needed, free and missing, and nothing staged.
- **FR-010**: The previous deployment is removed for room only when all of these hold: it is
  not pinned, not booted, mounted, current, candidate or staged; the current deployment has
  been current for 3 days by a clock that has not gone back; and its own room makes the
  difference. The state stops naming it before it is deleted.

### What is reported

- **FR-011**: `update` and `update --check` report, beside the size of the base's download:
  about how many bytes of added packages come on top, and how many KiB are missing (0:
  enough). A check with too little room is still `available`.
- **FR-012**: On a metered network or a low battery an automatic update waits when it would
  download a base or packages (014 FR-013).
- **FR-013**: A failed update reports `no-room` when the room was short at any point, and
  `packages` when the added packages don't install on the new base.
- **FR-014**: Every failed update is one line in the system log with the reason in words.
- **FR-015**: A run that removed a restore point reports the time it was last in use.

## Success criteria

- **SC-001**: With 100 MB of added packages that don't change, an update's new deployment
  takes less than 5 MB of its own, and is prepared with less free space than the packages'
  size.
- **SC-002**: In host tests, with both package manager generations, the result of the steps is
  identical to doing it at once (but for what an install script makes at random), and every
  file of the running deployment is unchanged after every test.
- **SC-003**: The rules of Scenarios 2 to 4 hold in host tests, each case on its own.
- **SC-004**: On the Note Air with 1.6 GB of added packages and 0.5 GB free, the update that
  was refused before is prepared, started and accepted.

## Assumptions

- The package lists are as new as the packages: a version the lists don't have makes the plan
  fail and the replay run at once.
- Two names of one file in the data partition's file system keep the content once; storage
  damage to it reaches every deployment that has it, as it does for a base shared by
  deployments.
- The packages are still downloaded for every update. Not downloading the unchanged ones is a
  later feature.
