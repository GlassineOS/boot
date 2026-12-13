// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * glassine-layer: what glassine-deploy does with the files of overlay layers
 * (specs/015-update-room). The layers must not be mounted as an upper while it
 * runs on them, except REF, which is only read.
 *
 *   glassine-layer share LAYER REF
 *       every file of LAYER that REF has at the same path with the same content,
 *       owner, mode, times and attributes becomes a hard link to REF's. REF is a
 *       layer nothing writes to (a deployment's build layer). Prints
 *       "files=N kib=K".
 *   glassine-layer merge STEP BUILD BASE
 *       STEP, the upper of an overlay on BUILD over BASE, goes into BUILD, so that
 *       BUILD over BASE shows what STEP over BUILD over BASE showed. Moves names
 *       only. STEP is empty afterwards. A cut merge leaves a BUILD to throw away.
 *   glassine-layer usage DIR
 *       "kib=K own=O": what DIR takes, and what deleting it would free (a file
 *       with a name outside DIR frees nothing).
 *
 * Walks by directory descriptors and never follows a symlink: a layer may hold
 * any link a package or a person made.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/xattr.h>
#include <unistd.h>

#define OVL "trusted.overlay."
#define OPAQUE OVL "opaque"
#define DIRFL (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

static void die(const char *fmt, ...)
{
	int e = errno;
	va_list ap;
	fputs("glassine-layer: ", stderr);
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	if (e)
		fprintf(stderr, ": %s", strerror(e));
	fputc('\n', stderr);
	exit(1);
}

static void *xmalloc(size_t n)
{
	void *p = malloc(n ? n : 1);
	if (!p)
		die("out of memory");
	return p;
}

/* the names of a directory, read before anything in it changes */
struct names { char **v; size_t n; };

static struct names read_names(int dfd)
{
	struct names r = { NULL, 0 };
	size_t cap = 0;
	struct dirent *e;
	int fd = openat(dfd, ".", DIRFL);
	DIR *d = fd < 0 ? NULL : fdopendir(fd);
	if (!d)
		die("cannot read a directory");
	while (errno = 0, (e = readdir(d))) {
		if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
			continue;
		if (r.n == cap) {
			cap = cap ? cap * 2 : 64;
			r.v = realloc(r.v, cap * sizeof *r.v);
			if (!r.v)
				die("out of memory");
		}
		r.v[r.n] = strdup(e->d_name);
		if (!r.v[r.n++])
			die("out of memory");
	}
	if (errno)
		die("cannot read a directory");
	closedir(d);
	return r;
}

static void free_names(struct names *r)
{
	while (r->n)
		free(r->v[--r->n]);
	free(r->v);
}

static int is_whiteout(const struct stat *s)
{
	return S_ISCHR(s->st_mode) && s->st_rdev == 0;
}

/* lstat of NAME in dfd; 0 = there is none */
static int there(int dfd, const char *name, struct stat *s)
{
	if (dfd < 0)
		return 0;
	if (!fstatat(dfd, name, s, AT_SYMLINK_NOFOLLOW))
		return 1;
	if (errno == ENOENT || errno == ENOTDIR)
		return 0;
	die("cannot read %s", name);
	return 0;
}

/* --- extended attributes -------------------------------------------------- */

struct xattrs { char *names; ssize_t len; };

static struct xattrs xlist(int fd)
{
	struct xattrs x = { NULL, 0 };
	ssize_t n = flistxattr(fd, NULL, 0);
	if (n < 0) {
		if (errno == ENOTSUP)
			return x;
		die("cannot list attributes");
	}
	x.names = xmalloc(n);
	x.len = n ? flistxattr(fd, x.names, n) : 0;
	if (x.len < 0)
		die("cannot list attributes");
	return x;
}

static char *xget(int fd, const char *name, ssize_t *len)
{
	ssize_t n = fgetxattr(fd, name, NULL, 0);
	char *v;
	if (n < 0)
		return NULL;
	v = xmalloc(n);
	*len = n ? fgetxattr(fd, name, v, n) : 0;
	if (*len < 0) {
		free(v);
		return NULL;
	}
	return v;
}

static int is_ovl(const char *n)
{
	return !strncmp(n, OVL, sizeof OVL - 1);
}

/* 1 when every attribute of a is on b with the same value and neither has one of
 * overlayfs's own (a copied-up or a metadata-only file is not what it seems) */
static int xsub(int a, int b)
{
	struct xattrs x = xlist(a);
	int same = 1;
	for (char *p = x.names; same && p && p < x.names + x.len; p += strlen(p) + 1) {
		ssize_t la = 0, lb = 0;
		char *va, *vb;
		if (is_ovl(p)) {
			same = 0;
			break;
		}
		va = xget(a, p, &la);
		vb = xget(b, p, &lb);
		same = va && vb && la == lb && !memcmp(va, vb, la);
		free(va);
		free(vb);
	}
	free(x.names);
	return same;
}

/* --- share ---------------------------------------------------------------- */

static unsigned long long sh_files, sh_blocks;

static int same_content(int a, int b)
{
	static char ba[1 << 20], bb[1 << 20];
	for (;;) {
		ssize_t n = 0, m = 0, r;
		while (n < (ssize_t)sizeof ba && (r = read(a, ba + n, sizeof ba - n)) != 0) {
			if (r < 0)
				return 0;
			n += r;
		}
		while (m < (ssize_t)sizeof bb && (r = read(b, bb + m, sizeof bb - m)) != 0) {
			if (r < 0)
				return 0;
			m += r;
		}
		if (n != m || memcmp(ba, bb, n))
			return 0;
		if (!n)
			return 1;
	}
}

static int same_stat(const struct stat *a, const struct stat *b)
{
	return S_ISREG(a->st_mode) && S_ISREG(b->st_mode) && a->st_dev == b->st_dev &&
	       a->st_ino != b->st_ino && a->st_size == b->st_size && a->st_mode == b->st_mode &&
	       a->st_uid == b->st_uid && a->st_gid == b->st_gid &&
	       a->st_mtim.tv_sec == b->st_mtim.tv_sec && a->st_mtim.tv_nsec == b->st_mtim.tv_nsec;
}

static void share_file(int lfd, int rfd, const char *name, const struct stat *ls)
{
	struct stat rs, ra, la;
	char tmp[64];
	int a, b;

	if (!ls->st_size || !there(rfd, name, &rs) || !same_stat(ls, &rs))
		return;
	a = openat(lfd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
	b = openat(rfd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
	if (a < 0 || b < 0 || fstat(a, &la) || fstat(b, &ra) || !same_stat(&la, &ra) ||
	    !xsub(a, b) || !xsub(b, a) || !same_content(a, b))
		goto out;
	snprintf(tmp, sizeof tmp, ".glassine-layer.%ld", (long)getpid());
	/* a link that can't be made (the file's link count is full) keeps the copy */
	if (linkat(rfd, name, lfd, tmp, 0))
		goto out;
	if (there(lfd, tmp, &rs) && rs.st_ino == ra.st_ino && !renameat(lfd, tmp, lfd, name)) {
		sh_files++;
		if (la.st_nlink == 1)
			sh_blocks += la.st_blocks;
	} else {
		unlinkat(lfd, tmp, 0);
	}
out:
	if (a >= 0)
		close(a);
	if (b >= 0)
		close(b);
}

static void share_dir(int lfd, int rfd)
{
	struct names r = read_names(lfd);
	struct stat d, s;
	if (fstat(lfd, &d))
		die("cannot read a directory");
	for (size_t i = 0; i < r.n; i++) {
		if (!there(lfd, r.v[i], &s))
			continue;
		if (S_ISREG(s.st_mode)) {
			share_file(lfd, rfd, r.v[i], &s);
		} else if (S_ISDIR(s.st_mode)) {
			int l = openat(lfd, r.v[i], DIRFL), f = openat(rfd, r.v[i], DIRFL);
			if (l < 0)
				die("cannot open %s", r.v[i]);
			if (f >= 0) {
				share_dir(l, f);
				close(f);
			}
			close(l);
		}
	}
	/* the links changed the directory's time */
	struct timespec t[2] = { d.st_atim, d.st_mtim };
	if (futimens(lfd, t))
		die("cannot set a directory's time");
	free_names(&r);
}

/* --- merge ---------------------------------------------------------------- */

static void remove_tree(int dfd, const char *name)
{
	struct stat s;
	if (!there(dfd, name, &s))
		return;
	if (S_ISDIR(s.st_mode)) {
		int fd = openat(dfd, name, DIRFL);
		if (fd < 0)
			die("cannot open %s", name);
		struct names r = read_names(fd);
		for (size_t i = 0; i < r.n; i++)
			remove_tree(fd, r.v[i]);
		free_names(&r);
		close(fd);
	}
	if (unlinkat(dfd, name, S_ISDIR(s.st_mode) ? AT_REMOVEDIR : 0))
		die("cannot remove %s", name);
}

static int is_opaque(int fd)
{
	char v = 0;
	return fgetxattr(fd, OPAQUE, &v, 1) == 1 && v == 'y';
}

static void set_opaque(int dfd, const char *name)
{
	int fd = openat(dfd, name, DIRFL);
	if (fd < 0 || fsetxattr(fd, OPAQUE, "y", 1, 0))
		die("cannot mark %s", name);
	close(fd);
}

static void move(int sfd, int bfd, const char *name)
{
	if (renameat(sfd, name, bfd, name))
		die("cannot move %s", name);
}

/* the layer's content must be all there is to it: a file or a directory that names
 * another one in a lower layer (metacopy, redirect_dir) can't be moved */
static void no_redirect(int fd, const char *name)
{
	char v[1];
	static const char *const bad[] = { OVL "redirect", OVL "metacopy" };
	for (int i = 0; i < 2; i++) {
		if (fgetxattr(fd, bad[i], v, 0) >= 0) {
			errno = 0;
			die("%s refers to another layer (%s)", name, bad[i]);
		}
	}
}

/* mode, owner, attributes and times of directory s onto b; b's overlay marks stay */
static void copy_dir_meta(int s, int b, const struct stat *st)
{
	struct xattrs x = xlist(b);
	for (char *p = x.names; p && p < x.names + x.len; p += strlen(p) + 1) {
		ssize_t n;
		char *v;
		if (is_ovl(p))
			continue;
		v = xget(s, p, &n);
		if (!v && fremovexattr(b, p))
			die("cannot remove an attribute");
		free(v);
	}
	free(x.names);
	if (fchown(b, st->st_uid, st->st_gid) || fchmod(b, st->st_mode & 07777))
		die("cannot set a directory's owner or mode");
	x = xlist(s);
	for (char *p = x.names; p && p < x.names + x.len; p += strlen(p) + 1) {
		ssize_t n = 0;
		char *v;
		if (is_ovl(p))
			continue;
		v = xget(s, p, &n);
		if (!v || fsetxattr(b, p, v, n, 0))
			die("cannot copy an attribute");
		free(v);
	}
	free(x.names);
	struct timespec t[2] = { st->st_atim, st->st_mtim };
	if (futimens(b, t))
		die("cannot set a directory's time");
}

/* check_tree: no_redirect for everything in a tree that moves as a whole */
static void check_tree(int dfd, const char *name)
{
	struct stat s;
	int fd;
	if (!there(dfd, name, &s) || (!S_ISDIR(s.st_mode) && !S_ISREG(s.st_mode)))
		return;
	fd = openat(dfd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
	if (fd < 0)
		die("cannot open %s", name);
	no_redirect(fd, name);
	if (S_ISDIR(s.st_mode)) {
		struct names r = read_names(fd);
		for (size_t i = 0; i < r.n; i++)
			check_tree(fd, r.v[i]);
		free_names(&r);
	}
	close(fd);
}

/* step dir sfd into build dir bfd; lfd: the base's directory there, or -1 */
static void merge_dir(int sfd, int bfd, int lfd)
{
	struct names r = read_names(sfd);
	struct stat sd, s, b, l;
	if (fstat(sfd, &sd))
		die("cannot read a directory");
	for (size_t i = 0; i < r.n; i++) {
		const char *n = r.v[i];
		int has;
		if (!there(sfd, n, &s))
			die("%s vanished", n);
		has = there(bfd, n, &b);
		if (is_whiteout(&s)) {
			/* deleted: build's goes, and the mark stays only where the base
			 * still has something to hide */
			remove_tree(bfd, n);
			if (there(lfd, n, &l))
				move(sfd, bfd, n);
			else if (unlinkat(sfd, n, 0))
				die("cannot remove %s", n);
			continue;
		}
		if (!S_ISDIR(s.st_mode)) {
			check_tree(sfd, n);
			if (has && S_ISDIR(b.st_mode))
				remove_tree(bfd, n);
			move(sfd, bfd, n);
			continue;
		}
		int sc = openat(sfd, n, DIRFL);
		if (sc < 0)
			die("cannot open %s", n);
		no_redirect(sc, n);
		if (has && S_ISDIR(b.st_mode) && !is_opaque(sc)) {
			int bc = openat(bfd, n, DIRFL), lc = -1;
			if (bc < 0)
				die("cannot open %s", n);
			if (lfd >= 0 && !is_opaque(bc))
				lc = openat(lfd, n, DIRFL);
			merge_dir(sc, bc, lc);
			if (lc >= 0)
				close(lc);
			close(bc);
			close(sc);
			if (unlinkat(sfd, n, AT_REMOVEDIR))
				die("cannot remove %s", n);
			continue;
		}
		close(sc);
		check_tree(sfd, n);
		/* a directory where build had something else (or a deletion mark): the
		 * base's directory of that name stays hidden */
		remove_tree(bfd, n);
		move(sfd, bfd, n);
		if (has && there(lfd, n, &l))
			set_opaque(bfd, n);
	}
	free_names(&r);
	copy_dir_meta(sfd, bfd, &sd);
}

/* --- usage ---------------------------------------------------------------- */

struct ino { dev_t dev; ino_t ino; nlink_t links, seen; unsigned long long blocks; };
static struct ino *tab;
static size_t tab_n, tab_cap;
static unsigned long long us_all, us_own;

static struct ino *slot(dev_t dev, ino_t ino)
{
	size_t i = (size_t)(ino * 11400714819323198485ULL) & (tab_cap - 1);
	while (tab[i].seen && (tab[i].ino != ino || tab[i].dev != dev))
		i = (i + 1) & (tab_cap - 1);
	return &tab[i];
}

static void seen(const struct stat *s)
{
	if (tab_n * 2 >= tab_cap) {
		struct ino *o = tab;
		size_t oc = tab_cap;
		tab_cap = oc ? oc * 2 : 4096;
		tab = calloc(tab_cap, sizeof *tab);
		if (!tab)
			die("out of memory");
		for (size_t i = 0; i < oc; i++)
			if (o[i].seen)
				*slot(o[i].dev, o[i].ino) = o[i];
		free(o);
	}
	struct ino *e = slot(s->st_dev, s->st_ino);
	if (!e->seen++) {
		e->dev = s->st_dev;
		e->ino = s->st_ino;
		e->links = s->st_nlink;
		e->blocks = s->st_blocks;
		tab_n++;
		us_all += s->st_blocks;
	}
	if (e->seen == e->links)
		us_own += e->blocks;
}

static void usage_dir(int dfd)
{
	struct names r = read_names(dfd);
	struct stat s;
	for (size_t i = 0; i < r.n; i++) {
		if (!there(dfd, r.v[i], &s))
			continue;       /* a running system's layer changes */
		if (S_ISDIR(s.st_mode)) {
			int fd = openat(dfd, r.v[i], DIRFL);
			us_all += s.st_blocks;
			us_own += s.st_blocks;
			if (fd < 0)
				continue;
			usage_dir(fd);
			close(fd);
		} else if (s.st_nlink > 1) {
			seen(&s);
		} else {
			us_all += s.st_blocks;
			us_own += s.st_blocks;
		}
	}
	free_names(&r);
}

static int open_dir(const char *p)
{
	int fd = open(p, DIRFL);
	if (fd < 0)
		die("cannot open %s", p);
	return fd;
}

int main(int argc, char **argv)
{
	if (argc == 4 && !strcmp(argv[1], "share")) {
		share_dir(open_dir(argv[2]), open_dir(argv[3]));
		printf("files=%llu kib=%llu\n", sh_files, sh_blocks / 2);
	} else if (argc == 5 && !strcmp(argv[1], "merge")) {
		merge_dir(open_dir(argv[2]), open_dir(argv[3]), open_dir(argv[4]));
	} else if (argc == 3 && !strcmp(argv[1], "usage")) {
		usage_dir(open_dir(argv[2]));
		printf("kib=%llu own=%llu\n", us_all / 2, us_own / 2);
	} else {
		fputs("usage: glassine-layer share LAYER REF | merge STEP BUILD BASE | usage DIR\n", stderr);
		return 2;
	}
	if (fflush(stdout)) {
		errno = 0;
		die("cannot write");
	}
	return 0;
}
