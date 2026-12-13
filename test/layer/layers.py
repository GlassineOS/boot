#!/usr/bin/env python3
"""glassine-layer against overlayfs: run by inner.sh, as root, on an ext4."""
import os, random, shutil, stat, subprocess, sys

TOOL, TOP = sys.argv[1:3]
fails = 0


def ok(name, good, more=""):
    global fails
    print(("ok   " if good else "FAIL ") + name + ("" if good else "  " + str(more)[:1500]))
    fails += not good


def run(*a):
    return subprocess.run([TOOL, *a], capture_output=True, text=True)


def tree(top, times=False):
    out = {}
    for d, ds, fs in os.walk(top):
        for n in ds + fs + (["."] if d == top else []):
            p = os.path.join(d, n)
            s = os.lstat(p)
            v = [stat.S_IFMT(s.st_mode), stat.S_IMODE(s.st_mode), s.st_uid, s.st_gid]
            if stat.S_ISREG(s.st_mode):
                v.append(open(p, "rb").read())
            elif stat.S_ISLNK(s.st_mode):
                v.append(os.readlink(p))
            elif stat.S_ISCHR(s.st_mode):
                v.append(s.st_rdev)
            if not stat.S_ISLNK(s.st_mode):
                v.append(sorted((x, os.getxattr(p, x)) for x in os.listxattr(p) if not x.startswith("trusted.overlay.")))
            if times and not stat.S_ISDIR(s.st_mode):
                v.append(s.st_mtime_ns)
            out[os.path.relpath(p, top)] = v
    return out


def mount(lowers, upper, work, at):
    # a work directory belongs to one upper (the kernel's index feature refuses another)
    subprocess.run(["rm", "-rf", work], check=True)
    for d in (upper, work, at):
        os.makedirs(d, exist_ok=True)
    subprocess.run(["mount", "-t", "overlay", "overlay", "-o",
                    "lowerdir=%s,upperdir=%s,workdir=%s,redirect_dir=off,metacopy=off" % (":".join(lowers), upper, work), at], check=True)


def umount(at):
    subprocess.run(["umount", at], check=True)


NAMES = ["a", "b", "c", "d d", "e\n", "-f"]


def rpath(r, depth=3):
    return os.path.join(*[r.choice(NAMES) for _ in range(r.randint(1, depth))])


def change(top, r, n):
    """n random changes under top; the same seed gives the same ones on the same tree"""
    for _ in range(n):
        p = os.path.join(top, rpath(r))
        op, q, blob = r.randrange(11), os.path.join(top, rpath(r)), bytes([r.randrange(256)]) * r.randint(0, 9000)
        try:
            if op <= 2:
                os.makedirs(os.path.dirname(p), exist_ok=True)
                open(p, "wb").write(blob)
            elif op == 3:
                os.makedirs(p, exist_ok=True)
            elif op == 4:
                shutil.rmtree(p) if os.path.isdir(p) and not os.path.islink(p) else os.unlink(p)
            elif op == 5:      # a directory replaced by a new one of the same name
                shutil.rmtree(p)
                os.mkdir(p)
                open(os.path.join(p, r.choice(NAMES)), "wb").write(blob)
            elif op == 6:
                os.symlink(r.choice(["/etc/x", "a", "../b"]), p)
            elif op == 7:
                os.chown(p, r.randrange(5), r.randrange(5), follow_symlinks=False)
                if not os.path.islink(p):
                    os.chmod(p, r.choice([0o755, 0o700, 0o4711, 0o1777]))
            elif op == 8:
                open(p, "ab").write(b"more")
            elif op == 9:
                # mv, not shutil.move: a directory of a lower layer is copied, with its owners
                if os.path.lexists(p):
                    subprocess.run(["mv", "-f", "--", p, q], stderr=subprocess.DEVNULL)
            else:
                if not os.path.islink(p):
                    os.setxattr(p, "user.t", blob[:20])
        except (OSError, shutil.Error):
            pass


# --- merge: random steps against one upper
bad = []
for seed in range(150):
    D = os.path.join(TOP, "m")
    shutil.rmtree(D, ignore_errors=True)
    base, build, one = (os.path.join(D, x) for x in ("base", "build", "one"))
    for d in (base, build, one):
        os.makedirs(d)
    change(base, random.Random(seed * 1000), 60)
    at, at2 = os.path.join(D, "at"), os.path.join(D, "at2")
    for step in range(4):
        up = os.path.join(D, "step")
        os.makedirs(up)
        mount([build, base], up, os.path.join(D, "work"), at)
        mount([base], one, os.path.join(D, "work2"), at2)
        change(at, random.Random(seed * 1000 + step + 1), 40)
        change(at2, random.Random(seed * 1000 + step + 1), 40)
        want, other = tree(at), tree(at2)
        same = want == other
        umount(at)
        umount(at2)
        p = run("merge", up, build, base)
        left = os.listdir(up)
        os.rmdir(up) if not left else None
        mount([build, base], os.path.join(D, "x"), os.path.join(D, "work"), at)
        got = tree(at)
        umount(at)
        shutil.rmtree(os.path.join(D, "x"))
        if p.returncode or left or not same or got != want:
            diff = [(k, str(want.get(k))[:90], str(got.get(k))[:90], str(other.get(k))[:90]) for k in set(got) | set(want) | set(other)
                    if not got.get(k) == want.get(k) == other.get(k)]
            bad.append((seed, step, p.returncode, p.stderr, left, same, diff[:4]))
            break
ok("merge: 150 random trees, 4 steps each: the merged build shows what the overlay showed", not bad, bad[:3])

# a step that moved part of itself to another layer must be refused, not half moved
D = os.path.join(TOP, "r")
for d in ("step/d", "build", "base"):
    os.makedirs(os.path.join(D, d))
os.setxattr(D + "/step/d", "trusted.overlay.redirect", b"e")
p = run("merge", D + "/step", D + "/build", D + "/base")
ok("merge: a redirected directory: refused", p.returncode == 1 and "another layer" in p.stderr, p)

# --- share
D = os.path.join(TOP, "s")
REF, LAY = D + "/ref", D + "/lay"
for d in (REF, LAY):
    os.makedirs(d + "/usr/bin")
    os.makedirs(d + "/etc")


def put(d, p, data, mode=0o644, t=1_700_000_000_123_456_789, own=(0, 0)):
    p = os.path.join(d, p)
    with open(p, "wb") as f:
        f.write(data)
    os.chown(p, *own)
    os.chmod(p, mode)
    os.utime(p, ns=(t, t))


big = os.urandom(3 << 20)
cases = {"same": {}, "content": {"data": big[:-1] + b"x"}, "mode": {"mode": 0o4644}, "time": {"t": 1}, "owner": {"own": (1, 0)}, "size": {"data": big[:-1]}}
for n, c in cases.items():
    put(REF, "usr/bin/" + n, big)
    put(LAY, "usr/bin/" + n, **{"data": big, **c})
put(REF, "usr/bin/cap", big), put(LAY, "usr/bin/cap", big)
subprocess.run(["setcap", "cap_net_raw+ep", REF + "/usr/bin/cap"], check=True)
put(REF, "usr/bin/capsame", big), put(LAY, "usr/bin/capsame", big)
for d in (REF, LAY):
    subprocess.run(["setcap", "cap_net_raw+ep", d + "/usr/bin/capsame"], check=True)
put(REF, "usr/bin/copied-up", big), put(LAY, "usr/bin/copied-up", big)
os.setxattr(REF + "/usr/bin/copied-up", "trusted.overlay.metacopy", b"")
put(REF, "etc/empty", b""), put(LAY, "etc/empty", b"")
put(LAY, "usr/bin/only-here", big)
# a directory of REF that is a symlink: not followed
os.makedirs(LAY + "/lib"), put(LAY, "lib/same", big), os.symlink("usr/bin", REF + "/lib")
os.symlink("same", LAY + "/usr/bin/ln"), os.symlink("same", REF + "/usr/bin/ln")
before, rbefore = tree(LAY, True), tree(REF, True)
dt = os.stat(LAY + "/usr/bin").st_mtime_ns
p = run("share", LAY, REF)
linked = sorted(n for n in os.listdir(LAY + "/usr/bin") if os.path.lexists(REF + "/usr/bin/" + n)
                and os.lstat(LAY + "/usr/bin/" + n).st_ino == os.lstat(REF + "/usr/bin/" + n).st_ino)
ok("share: exactly the files that are the same in everything", p.returncode == 0 and linked == ["capsame", "same"], (linked, p))
ok("share: says how much", p.stdout == "files=2 kib=%d\n" % (2 * 3072), p.stdout)
ok("share: both layers read as before, the directory's time too", tree(LAY, True) == before and tree(REF, True) == rbefore
   and os.stat(LAY + "/usr/bin").st_mtime_ns == dt)
ok("share: a REF directory that is a symlink is not followed", os.stat(LAY + "/lib/same").st_nlink == 1)
ok("share: again: nothing left to do", run("share", LAY, REF).stdout == "files=0 kib=0\n")

# --- the promise: a write through an overlay never reaches a shared file
at = D + "/at"
mount([LAY, D + "/etc-none"] if os.makedirs(D + "/etc-none", exist_ok=True) else [LAY, D + "/etc-none"], D + "/up", D + "/wk", at)
with open(at + "/usr/bin/same", "r+b") as f:
    f.write(b"changed in place")
os.chmod(at + "/usr/bin/capsame", 0o600)
os.unlink(at + "/usr/bin/copied-up")
umount(at)
ok("a write, a chmod and a delete on top: the shared files are unchanged", tree(LAY, True) == before and tree(REF, True) == rbefore)

# --- usage
u = dict(x.split("=") for x in run("usage", LAY).stdout.split())
du = int(subprocess.run(["du", "-sk", LAY], capture_output=True, text=True).stdout.split()[0])
ok("usage: kib is what du says, own leaves out the shared files", abs(int(u["kib"]) - du) <= 8 and int(u["kib"]) - int(u["own"]) == 2 * 3072, (u, du))
os.link(LAY + "/usr/bin/only-here", LAY + "/usr/bin/only-here-2")
u2 = dict(x.split("=") for x in run("usage", LAY).stdout.split())
ok("usage: two names inside count once and are its own", u2 == u, (u, u2))
free0 = os.statvfs(TOP)
shutil.rmtree(LAY)
os.sync()
free1 = os.statvfs(TOP)
freed = (free1.f_bfree - free0.f_bfree) * free0.f_frsize // 1024
ok("usage: own is what deleting it frees", abs(freed - int(u["own"])) <= 64, (freed, u))
ok("the reference is whole after the layer is gone", tree(REF, True) == rbefore)
print("%d failed" % fails)
sys.exit(bool(fails))
