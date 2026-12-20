// SPDX-License-Identifier: CDDL-1.0
/*
 * Small, separate opener. Only system frameworks run before permanent
 * privilege drop. No ZFS parsing or client code runs with elevated rights.
 */
#include <sys/stat.h>
#include <sys/file.h>
#include <mach-o/dyld.h>
#include <err.h>
#include <errno.h>
#include <grp.h>
#include <limits.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "fskit_disks.h"

static void
usage(void)
{
	errx(2, "usage: zfs-fskit-disks [--virtual] [--confirm-destroy] "
	    "[--socket PATH] create|status|serve|serve-ro|scrub|snapshot "
	    "POOL UUID1 UUID2 UUID3 UUID4 [SNAP]\n"
	    "For status and serve-ro, replace one missing member UUID with -.");
}

/* This is never installed setuid. Allow sudo on behalf of an ordinary
 * local account, or an ordinary session with existing device access. */
static uid_t
caller(void)
{
	if (getuid() != geteuid() || getgid() != getegid())
		errx(1, "set-id execution is unsupported");
	if (getuid())
		return (getuid());
	const char *user = getenv("SUDO_UID");
	if (!user || !*user || strspn(user, "0123456789") != strlen(user))
		errx(1, "use sudo from an ordinary account");
	errno = 0;
	unsigned long n = strtoul(user, NULL, 10);
	if (!n || n >= INT_MAX || errno || !getpwuid((uid_t)n))
		errx(1, "invalid caller");
	return ((uid_t)n);
}

static void
drop_privileges(uid_t uid)
{
	if (!geteuid()) {
		struct passwd *pw = getpwuid(uid);
		if (!pw)
			errx(1, "unknown caller");
		gid_t gid = pw->pw_gid;
		if (gid == 0 || setgroups(1, &gid) ||
		    setgid(gid) || setuid(uid))
			err(1, "drop privileges");
	}
	if (!uid || getuid() != uid || geteuid() != uid || !setuid(0))
		errx(1, "unable to drop privileges permanently");
}

int
main(int argc, char **argv)
{
	uid_t uid = caller();
	bool image = false, confirm = false;
	char *socket = NULL;
	int pos = 1;
	if (pos < argc && !strcmp(argv[pos], "--virtual")) {
		image = true;
		pos++;
	}
	if (pos < argc && !strcmp(argv[pos], "--confirm-destroy")) {
		confirm = true;
		pos++;
	}
	if (pos + 1 < argc && !strcmp(argv[pos], "--socket")) {
		socket = argv[pos + 1];
		pos += 2;
	}
	if (pos + 6 > argc)
		usage();
	char *op = argv[pos], *pool = argv[pos + 1], **refs = argv + pos + 2;
	bool create = !strcmp(op, "create");
	bool snapshot = !strcmp(op, "snapshot");
	bool serving = !strcmp(op, "serve") || !strcmp(op, "serve-ro");
	bool readonly = !strcmp(op, "status") || !strcmp(op, "serve-ro");
	if (argc != pos + 6 + snapshot || create != confirm ||
	    (socket && (!serving || *socket != '/')) ||
	    (!create && !snapshot && !serving && !readonly && strcmp(op, "scrub")))
		usage();
	fskit_disk_t before[FSKIT_DISKS], after[FSKIT_DISKS];
	int rc = fskit_disk_resolve(refs, image, false, readonly, before);
	if (rc)
		errc(1, rc, "cannot select the requested idle, distinct ZFS partitions");
	char inherited[FSKIT_DISKS][24];
	for (int i = 0; i < FSKIT_DISKS; i++) {
		if (!before[i].omitted) {
			int flags = (readonly ? O_RDONLY : O_RDWR) |
			    O_NOFOLLOW_ANY | O_EXLOCK | O_EXCL | O_NONBLOCK;
			int fd = open(before[i].path, flags);
			if (fd < 0)
				err(1, "cannot exclusively open member %d", i + 1);
			before[i].fd = fd;
			rc = fskit_disk_check(&before[i], fd, readonly);
			if (rc || fd <= STDERR_FILENO)
				errc(1, rc ? rc : EBADF, "device access, identity or lock");
		}
		snprintf(inherited[i], sizeof (inherited[i]), "%d", before[i].fd);
	}
	drop_privileges(uid);
	rc = fskit_disk_resolve(refs, image, true, readonly, after);
	if (rc)
		errc(1, rc, "selection changed after opening");
	for (int i = 0; i < FSKIT_DISKS; i++)
		if (before[i].partition != after[i].partition ||
		    before[i].parent != after[i].parent ||
		    fskit_disk_check(&after[i], before[i].fd, readonly))
			errx(1, "media changed after opening");

	char executable[PATH_MAX], path[PATH_MAX], endpoint[PATH_MAX];
	uint32_t n = sizeof (executable);
	if (_NSGetExecutablePath(executable, &n) || !realpath(executable, path))
		errx(1, "cannot locate sibling pool service");
	char *name = strrchr(path, '/');
	if (!name || strlcpy(name + 1, "zfs-fskit-pool",
	    sizeof (path) - (name + 1 - path)) >= sizeof (path) - (name + 1 - path))
		errx(1, "pool service path is too long");
	char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL, NULL};
	if (socket) {
		if (snprintf(endpoint, sizeof (endpoint), "ZFS_FSKIT_SOCKET=%s",
		    socket) >= (int)sizeof (endpoint))
			usage();
		env[1] = endpoint;
	}
	char *args[] = {path, image ? "--virtual-fds" : "--disk-fds",
	    create ? "create-confirmed" : op, pool,
	    refs[0], refs[1], refs[2], refs[3], inherited[0], inherited[1],
	    inherited[2], inherited[3], snapshot ? refs[4] : NULL, NULL};
	execve(path, args, env);
	err(1, "start unprivileged pool service");
}
