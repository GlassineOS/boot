"""view.py TOP: every name under TOP with its mode, owner, content and attributes; the
package manager's database in a fixed order, its log, triggers and script archive aside."""
import hashlib, os, stat, sys

top = sys.argv[1]
for d, ds, fs in sorted(os.walk(top)):
    for n in sorted(ds + fs):
        p = os.path.join(d, n)
        s = os.lstat(p)
        r = os.path.relpath(p, top)
        v, x = "", ""
        if stat.S_ISREG(s.st_mode):
            b = open(p, "rb").read()
            if r.endswith("apk/db/installed"):
                b = b"\n\n".join(sorted(b.strip().split(b"\n\n")))
            elif r == "etc/machine-id":  # dbus's install script makes a random one
                b = b""
            elif r.endswith(("apk/db/scripts.tar", "apk/db/scripts.tar.gz", "apk/db/triggers", "var/log/apk.log")):
                b = b""
            v = hashlib.sha256(b).hexdigest()
        elif stat.S_ISLNK(s.st_mode):
            v = os.readlink(p)
        if not stat.S_ISLNK(s.st_mode):
            x = [(a, os.getxattr(p, a)) for a in sorted(os.listxattr(p)) if not a.startswith("trusted.overlay.")]
        print(repr(r), oct(s.st_mode), s.st_uid, s.st_gid, v, x)
