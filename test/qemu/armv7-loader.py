#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The driver of test/qemu/armv7-loader.sh, and the stand-in for the maker's bootloader.

  armv7-loader.py images OUT    the base images of both boot partitions, and the
                                device trees
  armv7-loader.py run OUT [STEP...]   the steps (a b c d e f g; default all)

Per start the stand-in takes the boot image out of p1, or out of p2 once when the guest
asked for "recovery", and starts QEMU with it: an image whose ramdisk is a packed
loader is a base layer (U-Boot as -bios, the ramdisk at 0x48000000), any other one is
started with -kernel. The guest is an agent (armv7-loader-init.sh)."""
import concurrent.futures
import hashlib
import importlib.util
import os
import random
import re
import shutil
import struct
import subprocess
import sys
import threading
import time
import traceback

MODE, OUT = sys.argv[1], sys.argv[2]
SIG = '5a0c3e7d'
OFF = 8 << 20
P1, P2, P3 = 38912 * 512, 169984 * 512, 301056 * 512
MACHINE = ['-cpu', 'cortex-a15', '-smp', '1', '-m', '512']
REGIONS = {'mbr+gap': (0, P1), 'p1 base': (P1, P1 + OFF), 'p2 base': (P2, P2 + OFF), 'p2 area': (P2 + OFF, P3)}
WORKERS = 5


# --- the images and device trees -----------------------------------------------------
def images():
    spec = importlib.util.spec_from_file_location('pack', '/in/pack-loader.py')
    pack = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(pack)
    uboot, loader = open('/in/u-boot.bin', 'rb').read(), open('/in/loader.efi', 'rb').read()
    for part in (1, 2):
        ram = pack.pack(loader, part, OFF)
        page = 2048
        pad = lambda b: b + bytes(-len(b) % page)
        head = b'ANDROID!' + struct.pack('<10I', len(uboot), 0x80808000, len(ram), 0x84000000, 0, 0, 0x80800100, page, 0, 0)
        with open(f'{OUT}/base{part}.img', 'wb') as f:
            f.write(pad(head) + pad(uboot) + pad(ram))
    d = f'{OUT}/dtb'
    os.makedirs(d, exist_ok=True)
    subprocess.run(['qemu-system-arm', '-M', f'virt,highmem=off,dumpdtb={d}/qemu.dtb', *MACHINE, '-nographic'], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    # QEMU pads its tree to 1 MiB, the most the loader takes: packed to what it holds
    subprocess.run(['dtc', '-q', '-I', 'dtb', '-O', 'dtb', '-o', f'{d}/good.dtb', f'{d}/qemu.dtb'], check=True)
    # a tree a kernel can't get far with: no timer, so it stops before any userspace
    shutil.copy(f'{d}/good.dtb', f'{d}/hang.dtb')
    subprocess.run(['fdtput', '-r', f'{d}/hang.dtb', '/timer'], check=True)


# --- checks ----------------------------------------------------------------------------
results, lock, timings, took = [], threading.Lock(), [], {}


def ok(what, cond, detail=''):
    with lock:
        results.append((bool(cond), what))
        print(('QTEST ok   ' if cond else 'QTEST FAIL ') + what + ('' if cond or not detail else f'  [{detail}]'), flush=True)
    return cond


def note(*a):
    with lock:
        print('     ', *a, flush=True)


# --- disks and starts --------------------------------------------------------------------
class Disk:
    def __init__(self, path, name, expect=None, once=False):
        self.path, self.name, self.once, self.n = path, name, once, 0
        self.expect = expect or self.hashes()

    def hashes(self):
        h = {}
        with open(self.path, 'rb') as f:
            for k, (a, b) in REGIONS.items():
                f.seek(a)
                h[k] = hashlib.sha256(f.read(b - a)).hexdigest()
        return h

    def copy(self, name):
        path = f'{OUT}/disks/{name}.img'
        subprocess.run(['cp', '--sparse=always', self.path, path], check=True)
        return Disk(path, name, dict(self.expect), self.once)

    def outside(self, what, written=()):
        """Everything outside p1's area and p3/p4 as it was, but the regions `written`."""
        now = self.hashes()
        changed = [k for k in REGIONS if now[k] != self.expect[k] and k not in written]
        if changed:
            ok(f'{what}: nothing outside the boot area and p3/p4 written', False, ', '.join(changed))
        else:
            with lock:
                results.append((True, f'{what}: outside unchanged'))
        self.expect = now


class VM:
    def __init__(self, disk, label=None, limit=240, written=()):
        disk.n += 1
        self.disk, self.written = disk, written
        self.label = f'{disk.name}-{disk.n}' + (f'-{label}' if label else '')
        self.slot, disk.once = (2 if disk.once else 1), False
        d = f'{OUT}/run/{disk.name}'
        os.makedirs(d, exist_ok=True)
        k, r, c = f'{d}/kernel', f'{d}/ramdisk', f'{d}/cmdline'
        subprocess.run(['python3', '-I', '/p/test/qemu/armv7-slot.py', disk.path, str(self.slot), k, r, c], check=True)
        self.base = open(r, 'rb').read(8) == b'GLLOADER'
        boot = (['-bios', '/in/u-boot.bin', '-device', f'loader,file={r},addr=0x48000000,force-raw=on'] if self.base
                else ['-kernel', k, '-initrd', r, '-append', open(c).read()])
        self.buf, self.t0, self.cond, self.eof, self.times, self.nid = '', time.time(), threading.Condition(), False, {}, 0
        self.p = subprocess.Popen(['qemu-system-arm', '-M', 'virt,highmem=off', *MACHINE, '-nographic', '-no-reboot', '-net', 'none', *boot,
                                   '-drive', f'if=none,id=d,file={disk.path},format=raw', '-device', 'virtio-blk-device,drive=d'],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.th = threading.Thread(target=self._read, daemon=True)
        self.th.start()
        m = self.wait(r'QTEST READY (\S+) (.*)\n|QTEST HANG|the loader came back|QTEST RECOVERY (.*)\n', limit)
        if m is None:
            self.result = 'exit' if self.eof else 'timeout'
        elif m.group(0).startswith('QTEST READY'):
            self.result, self.krel, self.cmdline = 'ready', m.group(1), m.group(2).strip()
        elif m.group(0).startswith('QTEST RECOVERY'):
            self.result, self.cmdline = 'recovery', m.group(3).strip()
        else:
            self.result = 'hang' if 'HANG' in m.group(0) else 'back'
        s = re.findall(r'START_KERNEL ([0-9a-f]{16})', self.buf)
        self.started = s[-1] if s else None
        if self.result == 'ready':
            with lock:
                timings.append((self.base, self.times.get('loader'), time.time() - self.t0))
        else:
            self.end()

    def _read(self):
        with open(f'{OUT}/logs/{self.label}.log', 'wb') as log:
            while True:
                b = os.read(self.p.stdout.fileno(), 4096)
                if not b:
                    break
                log.write(b)
                log.flush()
                with self.cond:
                    self.buf += b.decode('latin1').replace('\r', '')
                    if 'loader' not in self.times and 'START_KERNEL' in self.buf:
                        self.times['loader'] = time.time() - self.t0
                    self.cond.notify_all()
        with self.cond:
            self.eof = True
            self.cond.notify_all()

    def wait(self, pattern, limit, start=0):
        end = time.time() + limit
        with self.cond:
            while True:
                m = re.compile(pattern).search(self.buf, start)
                if m or self.eof or time.time() >= end:
                    return m
                self.cond.wait(min(1, end - time.time()) if end > time.time() else 0)

    def send(self, cmd):
        self.nid += 1
        at = len(self.buf)
        self.p.stdin.write(f'{self.nid} {cmd}\n'.encode())
        self.p.stdin.flush()
        return self.nid, at

    def sh(self, cmd, limit=240, quiet=False):
        """Run cmd in the guest: (status, output); status None when the guest went away."""
        t = time.time()
        n, at = self.send(cmd)
        m = self.wait(rf'QTEST END {n} (\d+)\n', limit, at)
        for what in ('bootarea make', 'bootarea base', ' install '):
            if what in f' {cmd}':
                took.setdefault(what.strip(), []).append(time.time() - t)
        if not m:
            return None, self.buf[at:]
        rc, out = int(m.group(1)), self.buf[at:m.start()]
        if rc and not quiet:
            note(f'{self.label}: `{cmd[:80]}` = {rc}: ' + ' | '.join(out.strip().splitlines()[-3:]))
        return rc, out

    def val(self, cmd):
        return self.sh(cmd)[1].strip()

    def running(self):
        m = re.search(r'glassine\.img=([0-9a-f]+)', self.cmdline)
        return m.group(1) if m else ''

    def area(self):
        rc, out = self.sh('area')
        m = re.search(r'^AREA (.*)$', out, re.M)
        a = dict(x.split('=', 1) for x in m.group(1).split()) if m else {}
        a['ok'] = rc == 0 and bool(m)
        return a

    def state(self, key):
        return self.val(f'kv {key}')

    def gone(self, limit=90):
        """Wait for the guest to restart by itself."""
        self.wait(r'(?!)', limit)
        return self.eof

    def kill(self):
        self.p.kill()
        self.end()

    def end(self):
        if not getattr(self, 'ended', False):
            self.ended = True
            self.p.kill()
            self.p.wait()
            self.th.join()
            if 'QTEST REBOOT-REASON recovery' in self.buf:
                self.disk.once = True
            self.disk.outside(self.label, self.written)

    def reboot(self):
        if not self.eof:
            self.send('sync; reboot -f')
            if not self.gone():
                ok(f'{self.label}: an ordered restart ends QEMU', False)
        self.end()


def release(vm):
    return 'new' if vm.krel.endswith('-lts') else 'old'


def settled(disk, want, label, **kw):
    """A start that reaches the system, running `want` (old/new), marked healthy."""
    v = VM(disk, label, **kw)
    if not ok(f'{v.label}: the system is up', v.result == 'ready', v.result):
        raise RuntimeError(f'{v.label}: {v.result}')
    if want:
        ok(f'{v.label}: the {want} kernel runs', release(v) == want, v.krel)
    rc, out = v.sh('healthy')
    ok(f'{v.label}: healthy mark and kernel verdict', rc == 0, out[-300:])
    return v


def trial(v, label, what, initramfs, dtb=None, limit=240):
    """Install `what` (OLD/NEW) in the running system v and ask for its trial: the
    candidate's id; v restarts."""
    rc, out = v.sh(f'glassine-bootimg install {what} --initramfs {initramfs}' + (f' --dtb {dtb}' if dtb else ''))
    ok(f'{label}: installed', rc == 0, out[-300:])
    cand = v.state('candidate_img')
    v.send('glassine-bootimg reboot-test')
    ok(f'{label}: reboot-test restarts', v.gone())
    v.end()
    return cand


def accept(disk, what, initramfs, name):
    """From a settled state: install, trial, accept; the new set's id."""
    v = settled(disk, None, f'{name}-install')
    cand = trial(v, f'{disk.name} {name}', what, initramfs)
    t = settled(disk, None, f'{name}-trial')
    ok(f'{t.label}: the trial runs the candidate and is accepted', t.running() == cand and t.state('current_img') == cand,
       f'{t.running()} {t.state("current_img")} {cand}')
    t.reboot()
    return cand


def U(n):
    """The name of start disk n (armv7-loader-files.sh)."""
    return f'00000000000{n}@1'


# --- the steps ----------------------------------------------------------------------------
def step_a(main):
    p2, p1 = f'PARTUUID={SIG}-02', f'PARTUUID={SIG}-01'
    q = '/run/glassine/system/qtest'
    v = VM(main, 'a-old', written=('p2 base', 'p2 area'))
    ok('a: the first start, the old way, is up', v.result == 'ready' and release(v) == 'old' and not v.base, v.result)
    rc, out = v.sh(f'glassine-bootimg bootarea make {p2} --set {OLD} --dtb {GOOD} --initramfs {U(1)} --key key_wait=0')
    ok('a: bootarea make on p2', rc == 0, out[-300:])
    rc, out = v.sh(f'glassine-bootimg bootarea base {p2} {q}/base2.img')
    ok('a: bootarea base on p2', rc == 0, out[-300:])
    v.send('/run/reboot-clean recovery')
    ok('a: asks for recovery once and restarts', v.gone())
    v.end()
    v = VM(main, 'a-p2', written=('p1 base', 'p2 area'))
    if not ok('a: the chain starts from p2 once', v.result == 'ready' and v.slot == 2 and 'boot area: partition 2' in v.buf, v.result):
        raise RuntimeError('no chain from p2')
    ok('a: glassine.boot= names p2', f'glassine.boot={p2}' in v.cmdline, v.cmdline)
    rc, out = v.sh('healthy')
    rc2, out2 = v.sh('area $BP2')
    ok('a: healthy on p2 (unmarked=0 in its area)', rc == 0 and rc2 == 0 and 'unmarked=0' in out2, out + out2)
    rc, out = v.sh(f'glassine-bootimg bootarea make {p1} --set {OLD} --dtb {GOOD} --initramfs {U(1)} --key key_wait=0 --default-slot')
    ok('a: bootarea make on p1 with --default-slot', rc == 0, out[-300:])
    rc, out = v.sh(f'glassine-bootimg bootarea base {p1} {q}/base1.img --default-slot')
    ok('a: bootarea base on p1', rc == 0, out[-300:])
    v.reboot()
    v = settled(main, 'old', 'a-p1')
    a = v.area()
    ok('a: an ordinary start through p1', v.slot == 1 and 'boot area: partition 1' in v.buf and 'glassine.boot' not in v.cmdline)
    ok('a: the running set recorded as the current one', a['ok'] and v.state('current_img') == v.running() == a.get('default') and a.get('unmarked') == '0', str(a))
    v.reboot()


def step_b(main):
    v = settled(main, 'old', 'b-install')
    first = v.running()
    cand = trial(v, 'b', NEW, U(1))
    t = settled(main, 'new', 'b-trial')
    a = t.area()
    ok('b: the trial accepted, the old set is the previous one',
       a['ok'] and t.running() == cand == a.get('default') == t.state('current_img') and a.get('previous') == first == t.state('previous_img'), str(a))
    t.reboot()
    v = settled(main, 'new', 'b-default')
    ok('b: the next start is the accepted set', v.running() == cand)
    v.reboot()


def step_c(main):
    cases = [('panic', U(2), None, 'a trial that panics'), ('initfail', U(3), None, 'a trial that fails in the initramfs'),
             ('hang', U(1), HANG, 'a trial that hangs before userspace'), ('health', U(7), None, 'a trial that fails its health check')]
    for name, irf, dtb, what in cases:
        v = settled(main, 'new', f'c-{name}-install')
        good = v.running()
        cand = trial(v, f'c {name}', OLD, irf, dtb)
        if name == 'health':
            t = VM(main, 'c-health-trial')
            ok('c health: the trial is up', t.result == 'ready' and t.running() == cand, t.result)
            t.sh('glassine-deploy-accept; GLASSINE_BI_HEALTH=false glassine-bootimg promote')
            t.reboot()
        else:
            t0 = time.time()
            t = VM(main, f'c-{name}-trial', limit=90 if name == 'hang' else 180)
            want = {'panic': (t.result == 'exit' and 'Kernel panic' in t.buf),
                    'initfail': (t.result == 'exit' and 'the kernel trial FAILED before switch_root' in t.buf),
                    'hang': (t.result == 'timeout' and 'glassine-boot:' not in t.buf)}[name]
            ok(f'c {name}: {what} (the loader started it)', want and t.started == cand, f'{t.result} {t.started} {cand}')
            note(f'c {name}: the trial start ended after {time.time() - t0:.0f} s')
        v = settled(main, 'new', f'c-{name}-after')
        a = v.area()
        ok(f'c {name}: the accepted set starts, the trial recorded failed',
           a['ok'] and v.running() == good == a.get('default') and v.state('failed_img') == cand and not v.state('candidate_img')
           and not a.get('trial') and not a.get('request'), f'{a} failed={v.state("failed_img")} cand={cand}')
        note(f'c {name}: previous set in the area: {a.get("previous") or "none"}')
        v.reboot()
        v = settled(main, 'new', f'c-{name}-again')
        ok(f'c {name}: not tried again by itself', v.running() == good and v.state('failed_img') == cand)
        v.reboot()


DAMAGE = ('l=$(losetup -f) && losetup -o $OFF $l $BP1 && mkdir -p /run/d && mount -t vfat $l /run/d && '
          'for s in {}; do printf XXXX | dd of=/run/d/glassine/sets/$s/vmlinuz bs=1 seek=100000 conv=notrunc; done; umount /run/d; losetup -d $l; sync')
FLAG = 'touch $(awk \'$1=="/dev/vda4"{print $2; exit}\' /proc/mounts)/qtest-hang && sync'


def until_up(disk, label, limit=8):
    """Starts until the system is up or the loader gives up: the starts seen."""
    seen = []
    for i in range(limit):
        v = VM(disk, f'{label}{i + 1}', limit=180)
        seen.append(v)
        note(f'{v.label}: {v.result}, set {v.started}')
        if v.result != 'hang':
            break
        v.end()
    return seen


def step_d_damaged(base):
    d = base.copy('d-damaged')
    v = settled(d, 'new', 'setup')
    a = v.area()
    default, previous = a.get('default'), a.get('previous')
    v.sh(DAMAGE.format(default))
    v.reboot()
    v = until_up(d, 'start')[-1]
    ok('d damaged: the first start ends at the previous set', v.result == 'ready' and v.running() == previous, f'{v.result} {v.started}')
    if v.result != 'ready':
        return
    rc, out = v.sh('healthy')
    a = v.area()
    note(f'd damaged: healthy={rc}; area {a}; state current={v.state("current_img")} previous={v.state("previous_img")}; '
         + v.val('glassine-bootimg status | head -n 3 | tr "\\n" " "'))
    for line in out.strip().splitlines()[-4:]:
        note('  ', line)
    v.reboot()
    v = VM(d, 'next')
    ok('d damaged: the next start is up on the previous set', v.result == 'ready' and v.running() == previous, f'{v.result} {v.started}')
    if v.result == 'ready':
        v.sh('healthy')
        rc, out = v.sh(f'glassine-bootimg install {NEW} --initramfs ' + U(4))
        ok('d damaged: a new kernel can be installed from there', rc == 0, out[-300:])
        v.reboot()


def step_d_hang(base):
    d = base.copy('d-hang')
    previous = None
    v = settled(d, 'new', 'setup')
    previous = v.running()
    v.reboot()
    cand = accept(d, NEW, U(5), 'u5')
    v = settled(d, 'new', 'flag')
    v.sh(FLAG)
    v.reboot()
    seen = until_up(d, 'start')
    v = seen[-1]
    hung = [x for x in seen if x.result == 'hang' and x.started == cand]
    ok(f'd hangs: after {len(hung)} starts of the default the previous set starts', len(hung) == 3 and v.result == 'ready' and v.running() == previous,
       f'{[(x.result, x.started) for x in seen]} want {previous}')
    if v.result != 'ready':
        return
    rc, out = v.sh('healthy')
    a = v.area()
    ok('d hangs: the healthy limit start rolls back: the previous set is the default',
       rc == 0 and a.get('default') == previous == v.state('current_img'), f'{a} {out[-400:]}')
    v.reboot()
    v = settled(d, 'new', 'after')
    ok('d hangs: the next start is that set', v.running() == previous and v.area().get('unmarked') == '0')
    v.reboot()


def step_e_damaged(base):
    d = base.copy('e-damaged')
    v = settled(d, 'new', 'setup')
    a = v.area()
    v.sh(DAMAGE.format(f'{a.get("default")} {a.get("previous")}'))
    v.reboot()
    v = VM(d, 'start')
    ok('e damaged: the loader returns, the base layer says so', v.result == 'back' and v.started is None, f'{v.result} {v.started}')


def step_e_hang(base):
    d = base.copy('e-hang')
    first = accept(d, NEW, U(5), 'u5')
    second = accept(d, NEW, U(6), 'u6')
    v = settled(d, 'new', 'flag')
    a = v.area()
    ok('e hangs: default and previous are the two sets that will hang', a.get('default') == second and a.get('previous') == first, str(a))
    v.sh(FLAG)
    v.reboot()
    seen = until_up(d, 'start')
    ok(f'e hangs: after {len(seen) - 1} hung starts the loader returns', seen[-1].result == 'back' and len(seen) == 5
       and [x.started for x in seen[:4]] == [second] * 3 + [first], f'{[(x.result, x.started) for x in seen]}')


# --- power cuts ------------------------------------------------------------------------------
# the kernel verdict on a trial (the health check's uptime of 90 s left out)
ACCEPT = 'GLASSINE_BI_HEALTH=true glassine-bootimg promote'


def cut_case(snap, name, op, n=None, delay=None):
    """One power cut in the operation `op`, at its n-th write or after delay seconds; then
    the next starts. False: n is past the last write."""
    d = snap.copy(name)
    v = VM(d, 'cut')
    if v.result != 'ready':
        ok(f'f {name}: the system is up before the cut', False, v.result)
        return True
    if op == 'promote':
        v.sh('glassine-deploy-accept')
    cmd = {'install': f'glassine-bootimg install {OLD} --initramfs ' + U(4), 'request': 'glassine-bootimg reboot-test',
           'promote': ACCEPT}[op]
    reached = True
    if n is not None:
        num, at = v.send(f'cut_at {n}; {cmd}')
        m = v.wait(rf'QTEST CUT|QTEST END {num} \d+', 240, at)
        reached = bool(m) and 'CUT' in m.group(0)
    else:
        v.send(cmd)
        time.sleep(delay)
    v.kill()
    if n is not None and not reached:
        os.unlink(d.path)
        return False
    how = f'at write {n}' if n is not None else f'after {delay:.2f} s'
    v = VM(d, 'next')
    if not ok(f'f {op} cut {how}: the next start is up', v.result == 'ready', f'{name}: {v.result}'):
        return True
    a = v.area()
    ok(f'f {op} cut {how}: every set the record names checks', a['ok'], str(a))
    started = f'{release(v)} {v.running()}'
    rc, out = v.sh('healthy')
    ok(f'f {op} cut {how}: healthy mark and verdict run', rc == 0, f'{name}: {out[-300:]}')
    v.reboot()
    v = VM(d, 'after')
    good = v.result == 'ready'
    if good:
        v.sh('healthy')
        a = v.area()
        good = a['ok'] and v.running() == a.get('default') == v.state('current_img') and not v.state('writing')
    ok(f'f {op} cut {how}: then record, state and running kernel agree', good, f'{name}: {v.result}')
    note(f'f {op} cut {how}: next start ran {started}, state then: {v.val("glassine-bootimg status | sed -n 2p") if v.result == "ready" else v.result}')
    v.reboot()
    os.unlink(d.path)
    return True


def step_f(base, pool):
    # the three states the operations start from
    s_install = base.copy('f-s-install')
    s_request = base.copy('f-s-request')
    v = settled(s_request, 'new', 'prep')
    rc, out = v.sh(f'glassine-bootimg install {OLD} --initramfs ' + U(4))
    ok('f: the candidate for the request and accept cuts installed', rc == 0, out[-300:])
    v.reboot()
    s_accept = s_request.copy('f-s-accept')
    v = settled(s_accept, 'new', 'prep')
    v.send('glassine-bootimg reboot-test')
    ok('f: the trial asked for', v.gone())
    v.end()
    states = {'install': s_install, 'request': s_request, 'promote': s_accept}
    # how long each takes, uncut
    states = {k: v for k, v in states.items() if k in os.environ.get('QTEST_OPS', 'install request promote').split()}
    took = {}       # the operations, uncut
    for op, s in states.items():
        d = s.copy(f'f-time-{op}')
        v = VM(d, 'time')
        if op == 'promote':
            v.sh('glassine-deploy-accept')
        t = time.time()
        if op == 'request':
            v.send('glassine-bootimg reboot-test')
            v.gone()
        else:
            v.sh({'install': f'glassine-bootimg install {OLD} --initramfs ' + U(4), 'promote': ACCEPT}[op])
            if op == 'promote':
                ok('f: the uncut verdict accepts the trial', v.state('current_img') == v.running(), v.state('current_img'))
        took[op] = time.time() - t
        v.reboot()
        os.unlink(d.path)
    note('f: uncut, ' + ', '.join(f'{k} {t:.1f} s' for k, t in took.items()))
    # every write
    for op, most in (('install', 12), ('request', 5), ('promote', 6)):
        if op not in states:
            continue
        futs = [pool.submit(cut_case, states[op], f'f-{op}-w{n}', op, n=n) for n in range(most)]
        reached = [f.result() for f in futs]
        k = sum(reached)
        ok(f'f {op}: cut at each of its {k} writes', 0 < k < most and reached == [True] * k + [False] * (most - k), str(reached))
    seed = int(os.environ.get('QTEST_SEED') or random.randrange(10**6))
    rnd = random.Random(seed)
    note(f'f: random moments, seed {seed}')
    futs = [pool.submit(cut_case, states[op], f'f-{op}-r{i}', op, delay=rnd.uniform(0.02, took[op]))
            for op, count in (('install', 4), ('request', 3), ('promote', 3)) if op in states for i in range(count)]
    for f in futs:
        f.result()


# --- the recovery ----------------------------------------------------------------------------
REC = '/run/glassine/system/qtest/rec'


def to_recovery(v, label, want):
    """`reboot recovery` in the running system v: the recovery `want` starts, once."""
    v.send('reboot_recovery')
    ok(f'{label}: reboot recovery restarts', v.gone())
    v.end()
    t = VM(v.disk, 'recovery', limit=180)
    ok(f'{label}: the recovery starts', t.result == 'recovery' and f'glassine.img={want}' in t.cmdline and 'why=' in t.buf,
       f'{t.result} want {want}')
    t.gone()
    t.end()


def update(v, label, was):
    """`recovery install` of the second image in the running system v: finished."""
    rc, out = v.sh(f'glassine-bootimg recovery install {REC}2', limit=600)
    a = v.area()
    ok(f'{label}: the update is finished: the new image, the same two sets, state agrees',
       rc == 0 and a['ok'] and a.get('recovery') not in ('', None, was['recovery']) and a.get('default') == was['default']
       and a.get('previous') == was['previous'] == v.state('previous_img'), f'{rc} {a} {out[-500:]}')
    return a.get('recovery'), out


def cut_rec(snap, n, was):
    """One cut at the n-th write of the update. False: n is past the last write."""
    d = snap.copy(f'g-cut{n}')
    v = VM(d, 'cut')
    if v.result != 'ready':
        ok(f'g cut {n}: the system is up before the cut', False, v.result)
        return True
    num, at = v.send(f'cut_at {n}; glassine-bootimg recovery install {REC}2')
    m = v.wait(rf'QTEST CUT|QTEST END {num} \d+', 600, at)
    reached = bool(m) and 'CUT' in m.group(0)
    v.kill()
    if not reached:
        ok(f'g cut {n}: past the last write the update ran to its end', bool(m), 'timeout')
        os.unlink(d.path)
        return False
    v = VM(d, 'next')
    if not ok(f'g cut at write {n}: the next start is the system', v.result == 'ready' and v.running() == was['default'], v.result):
        return True
    a = v.area()
    ok(f'g cut at write {n}: the default set, a named previous one and the named recovery check',
       a['ok'] and a.get('default') == was['default'] and a.get('previous') in ('', was['previous']) and bool(a.get('recovery')), str(a))
    v.sh('healthy')
    to_recovery(v, f'g cut at write {n}', a.get('recovery'))
    v = settled(d, 'new', 'again')
    update(v, f'g cut at write {n}', was)
    v.reboot()
    os.unlink(d.path)
    return True


def step_g(d, pool):
    p1 = f'PARTUUID={SIG}-01'
    q = '/run/glassine/system/qtest'
    v = VM(d, 'old', written=('p1 base',))
    ok('g: the first start, the old way, is up', v.result == 'ready' and not v.base, v.result)
    rc, out = v.sh(f'glassine-bootimg bootarea make {p1} --set {OLD} --dtb {GOOD} --initramfs {U(1)} --key key_wait=0 '
                   f'--recovery {REC}1 --default-slot', limit=600)
    ok('g: bootarea make with the recovery', rc == 0, out[-400:])
    rc, out = v.sh(f'glassine-bootimg bootarea base {p1} {q}/base1.img --default-slot')
    ok('g: bootarea base', rc == 0, out[-300:])
    v.reboot()
    d.outside('g: after base', ())
    v = settled(d, 'old', 'first')
    a = v.area()
    r1 = a.get('recovery')
    ok('g: through the base layer, the record names the recovery and it checks', v.base and a['ok'] and bool(r1), str(a))
    v.reboot()
    accept(d, NEW, U(4), 'u4')
    v = settled(d, 'new', 'two')
    was = v.area()
    ok('g: two kernel sets beside the recovery', was['ok'] and bool(was.get('previous')) and was.get('recovery') == r1, str(was))
    note('g: the area: ' + v.val('mkdir -p /run/d && l=$(losetup -f) && losetup -r -o $OFF $l $BP1 && mount -t vfat -o ro $l /run/d && '
                                 'du -k /run/d/glassine/sets/* /run/d/glassine/recovery/*; df -Pk /run/d; umount /run/d; losetup -d $l'))
    to_recovery(v, 'g', r1)
    v = settled(d, 'new', 'back')
    a = v.area()
    ok('g: the start after it is the system again, no request left',
       v.running() == was['default'] == a.get('default') and not a.get('request'), str(a))
    v.reboot()
    snap = d.copy('g-two')

    x = snap.copy('g-damaged')
    v = settled(x, 'new', 'setup')
    v.sh(DAMAGE.format(f'{was["default"]} {was["previous"]}'))
    v.reboot()
    for i in (1, 2):
        t = VM(x, f'start{i}', limit=180)
        ok(f'g both sets damaged: start {i} is the recovery', t.result == 'recovery' and f'glassine.img={r1}' in t.cmdline, t.result)
        t.gone()
        t.end()
    os.unlink(x.path)

    u = snap.copy('g-update')
    v = settled(u, 'new', 'update')
    r2, out = update(v, 'g uncut', was)
    ok('g: the update took the previous set out for room and brought it back', 'is taken out' in out and 'is back' in out, out[-500:])
    v.sh('healthy')
    to_recovery(v, 'g updated', r2)
    v = settled(u, 'new', 'back')
    v.reboot()
    os.unlink(u.path)

    most = 16
    futs = [pool.submit(cut_rec, snap, n, was) for n in range(most)]
    reached = [f.result() for f in futs]
    k = sum(reached)
    ok(f'g: cut at each of the {k} writes of the update', 8 <= k < most and reached == [True] * k + [False] * (most - k), str(reached))


def run(steps):
    global OLD, NEW, GOOD, HANG
    OLD, NEW = open(f'{OUT}/files/old').read().strip(), open(f'{OUT}/files/new').read().strip()
    GOOD, HANG = open(f'{OUT}/dtb/names').read().split()
    for x in ('logs', 'run', 'disks'):
        shutil.rmtree(f'{OUT}/{x}', ignore_errors=True)
        os.makedirs(f'{OUT}/{x}')
    main = Disk(f'{OUT}/disk.img', 'main')

    def guarded(f, *a):
        try:
            f(*a)
        except Exception as e:
            traceback.print_exc()
            ok(f'{f.__name__} ran to its end', False, repr(e))

    t0 = time.time()
    for_g = main.copy('g') if 'g' in steps else None      # g starts from the new disk
    after_b = None
    if set(steps) & set('abcdef'):
        guarded(step_a, main)
        guarded(step_b, main)
        after_b = main.copy('after-b')
    with concurrent.futures.ThreadPoolExecutor(WORKERS - 1) as pool:
        side = []
        if 'd' in steps:
            side += [pool.submit(guarded, step_d_damaged, after_b), pool.submit(guarded, step_d_hang, after_b)]
        if 'e' in steps:
            side += [pool.submit(guarded, step_e_damaged, after_b), pool.submit(guarded, step_e_hang, after_b)]
        if 'c' in steps:
            guarded(step_c, main)
        for f in side:
            f.result()
    if 'f' in steps:
        with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
            guarded(step_f, after_b, pool)
    if 'g' in steps:
        with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
            guarded(step_g, for_g, pool)
    for base, name in ((True, 'through the base layer'), (False, 'the old way (-kernel)')):
        t = [x for x in timings if x[0] == base]
        if t:
            up = sorted(x[2] for x in t)
            ld = sorted(x[1] for x in t if x[1] is not None)
            print(f'times, {name}: {len(t)} starts, to the agent median {up[len(up) // 2]:.1f} s (min {up[0]:.1f}, max {up[-1]:.1f})'
                  + (f', of that to START_KERNEL median {ld[len(ld) // 2]:.1f} s' if ld else ''))
    for what, t in took.items():
        print(f'times, {what} in the guest: {len(t)} runs, {min(t):.0f} to {max(t):.0f} s')
    fails = sum(1 for c, _ in results if not c)
    print(f'qemu armv7 loader: {len(results) - fails} ok, {fails} FAIL, {time.time() - t0:.0f} s')
    return 1 if fails else 0


if MODE == 'images':
    images()
else:
    sys.exit(run(sys.argv[3:] or list('abcdefg')))
