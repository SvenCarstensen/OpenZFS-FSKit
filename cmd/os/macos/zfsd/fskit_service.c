// SPDX-License-Identifier: CDDL-1.0
/*
 * Foreground, unprivileged service for a single four-member RAIDZ1 pool.
 * Management is deliberately offline. The mount socket cannot import,
 * replace, export, run arbitrary ioctls or choose host-side paths.
 */
#define FSKIT_NO_POSIX_WRAPPER
#include <sys/zfs_context.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <zfs_namecheck.h>
#include "fskit_pool.h"
#include "fskit_disks.h"
#include "fskit_rpc.h"

static volatile sig_atomic_t stopping;
static bool read_only;
static const int *disk_fds;

static void
terminate_service(int signo)
{
	(void) signo;
	stopping = 1;
}

/* Object numbers are not capabilities. Only accept objects already returned
 * by root, lookup or create in the current connection. Never let an RPC
 * identify a ZAP or an arbitrary internal DMU object by guessing its ID. */
struct handle {
	uint64_t id;
	bool directory;
	struct handle *next;
};

#define MAX_HANDLES 65536
static struct handle *handles[1024];
static size_t count;

static struct handle **
handle_slot(uint64_t obj)
{
	struct handle **slot = &handles[obj % ARRAY_SIZE(handles)];
	while (*slot && (*slot)->id != obj)
		slot = &(*slot)->next;
	return (slot);
}

static int
remember(const char *pool, uint64_t obj, struct handle *h)
{
	struct handle **slot = handle_slot(obj);
	if (*slot) {
		free(h);
		return (0);
	}
	zfs_item_attrs_t attr;
	int err = zfs_fskit_getattr(pool, obj, &attr);
	if (err) {
		free(h);
		return (err);
	}
	h->id = obj;
	h->directory = S_ISDIR(attr.mode);
	h->next = NULL;
	*slot = h;
	count++;
	return (0);
}

static void
forget(struct handle **slot)
{
	struct handle *h = *slot;
	*slot = h->next;
	free(h);
	count--;
}

static int
release_handle(const char *pool, struct handle **slot)
{
	zfs_item_attrs_t attr;
	int err = zfs_fskit_getattr(pool, (*slot)->id, &attr);
	if (!err && !read_only && !attr.nlink)
		err = zfs_fskit_reclaim(pool, (*slot)->id);
	if (!err)
		forget(slot);
	return (err);
}

static int
dispatch_request(const char *pool, fsr_request_t *q, fsr_reply_t *p, void *data)
{
	if (read_only) {
		switch (q->op) {
		case FSR_ROOT:
		case FSR_GETATTR:
		case FSR_STATFS:
		case FSR_LOOKUP:
		case FSR_READDIR:
		case FSR_READ:
		case FSR_READLINK:
		case FSR_RECLAIM:
			break;
		case FSR_SYNC:
			return (0);
		default:
			return (EROFS);
		}
	}
	uint64_t *v = p->value;
	struct handle **slot = handle_slot(q->obj);
	bool directory = *slot && (*slot)->directory;
	if (q->op != FSR_ROOT && q->op != FSR_STATFS && q->op != FSR_SYNC &&
	    !*slot)
		return (ESTALE);
	switch (q->op) {
	case FSR_ROOT:
	case FSR_CREATE:
	case FSR_SYMLINK:
	case FSR_LOOKUP: {
		if (q->op != FSR_ROOT && !directory)
			return (ENOTDIR);
		if (count >= MAX_HANDLES)
			return (EMFILE);
		struct handle *h = malloc(sizeof (*h));
		if (!h)
			return (ENOMEM);
		int err;
		if (q->op == FSR_ROOT)
			err = zfs_fskit_root_obj(pool, v);
		else if (q->op == FSR_LOOKUP)
			err = zfs_fskit_lookup(pool, q->obj, q->name, v);
		else if (q->op == FSR_SYMLINK)
			err = zfs_fskit_symlink(pool, q->obj, q->name, data,
			    geteuid(), getegid(), v);
		else
			err = zfs_fskit_create(pool, q->obj, q->name,
			    q->flags & (S_IFMT | 0777), geteuid(), getegid(), v);
		if (err) {
			free(h);
			return (err);
		}
		return (remember(pool, *v, h));
	}
	case FSR_STATFS:
		return (zfs_fskit_statfs(pool, v, v + 1, v + 2, v + 3));
	case FSR_GETATTR:
		return (zfs_fskit_getattr(pool, q->obj, &p->attr));
	case FSR_READDIR:
		if (!directory)
			return (ENOTDIR);
		return (zfs_fskit_readdir_next(pool, q->obj, q->value,
		    &p->dirent, &p->attr));
	case FSR_READ:
	case FSR_WRITE: {
		if (directory)
			return (EISDIR);
		if (q->value > INT64_MAX - q->length)
			return (EINVAL);
		size_t actual = 0;
		int err = q->op == FSR_READ ?
		    zfs_fskit_read(pool, q->obj, q->value, q->length, data,
		    &actual) :
		    zfs_fskit_write(pool, q->obj, q->value, q->length, data,
		    &actual);
		if (actual > q->length)
			return (EIO);
		*v = actual;
		return (err);
	}
	case FSR_LINK: {
		struct handle *dir = *handle_slot(q->value);
		if (!dir || !dir->directory)
			return (ESTALE);
		return (zfs_fskit_link(pool, q->obj, q->value, q->name));
	}
	case FSR_READLINK: {
		int err = zfs_fskit_readlink(pool, q->obj, data, q->length);
		if (!err) {
			*v = strnlen(data, q->length) + 1;
			if (*v > q->length)
				return (EIO);
		}
		return (err);
	}
	case FSR_TRUNCATE:
		if (q->value > INT64_MAX)
			return (EFBIG);
		return (zfs_fskit_truncate(pool, q->obj, q->value));
	case FSR_UNLINK:
		if (!directory || !*handle_slot(q->value))
			return (ESTALE);
		return (zfs_fskit_unlink(pool, q->obj, q->name, q->value,
		    q->flags != 0));
	case FSR_RENAME: {
		struct handle *target = *handle_slot(q->target);
		if (!directory || !target || !target->directory ||
		    !*handle_slot(q->value) ||
		    (q->expected && !*handle_slot(q->expected)))
			return (ESTALE);
		return (zfs_fskit_rename(pool, q->obj, q->name, q->value,
		    q->target, q->other, q->expected, q->flags != 0));
	}
	case FSR_RECLAIM:
		return (release_handle(pool, slot));
	case FSR_SYNC:
		return (zfs_fskit_sync(pool));
	default:
		return (ENOTSUP);
	}
}

static bool
valid_component(const char *s)
{
	return (*s && !strchr(s, '/') && strcmp(s, ".") && strcmp(s, ".."));
}

/* Nonzero return tears down the stream. Never retry a mutation after
 * transport failure. A failed operation with intact framing returns errno. */
static int
process(int fd, const char *pool, void *data)
{
	fsr_request_t q;
	fsr_reply_t p = { .version = FSR_VERSION };
	int err = fsr_recv(fd, &q, sizeof (q));
	if (err)
		return (err);
	if (q.version != FSR_VERSION || q.length > FSR_MAX_IO ||
	    (q.length && q.op != FSR_READ && q.op != FSR_WRITE &&
	    q.op != FSR_SYMLINK && q.op != FSR_READLINK) ||
	    ((q.op == FSR_SYMLINK || q.op == FSR_READLINK) &&
	    (!q.length || q.length > FSR_MAX_LINK)) ||
	    !memchr(q.name, 0, sizeof (q.name)) ||
	    !memchr(q.other, 0, sizeof (q.other)))
		return (EPROTO);
	if ((q.op == FSR_WRITE || q.op == FSR_SYMLINK) &&
	    (err = fsr_recv(fd, data, q.length)))
		return (err);
	if (q.op == FSR_SYMLINK && strnlen(data, q.length) != q.length - 1)
		return (EPROTO);
	bool dot = q.op == FSR_LOOKUP &&
	    (!strcmp(q.name, "..") || !strcmp(q.name, "."));
	if (((q.op == FSR_LOOKUP || q.op == FSR_CREATE || q.op == FSR_UNLINK ||
	    q.op == FSR_SYMLINK || q.op == FSR_LINK || q.op == FSR_RENAME) &&
	    !dot && !valid_component(q.name)) ||
	    (q.op == FSR_RENAME && !valid_component(q.other)))
		p.error = EINVAL;
	else
		p.error = dispatch_request(pool, &q, &p, data);
	err = fsr_send(fd, &p, sizeof (p));
	if (!err && !p.error && (q.op == FSR_READ || q.op == FSR_READLINK))
		err = fsr_send(fd, data, p.value[0]);
	return (err);
}

static int
handshake(int fd, const char *pool, uint64_t guid, bool busy)
{
	fsr_request_t q;
	fsr_reply_t p = { .version = FSR_VERSION };
	if (fsr_check_peer(fd) || fsr_recv(fd, &q, sizeof (q)))
		return (-1);
	if (q.version != FSR_VERSION || q.length ||
	    (q.op != FSR_PROBE && q.op != FSR_OPEN))
		p.error = EPROTO;
	else if (strncmp(q.name, pool, sizeof (q.name)))
		p.error = ENOENT;
	else if (q.op == FSR_OPEN && q.value != guid)
		p.error = ESTALE;
	else if (stopping || (q.op == FSR_OPEN && busy))
		p.error = EBUSY;
	else {
		p.value[0] = guid;
		p.value[1] = read_only;
	}
	if (fsr_send(fd, &p, sizeof (p)) || p.error || q.op != FSR_OPEN)
		return (-1);
	return (fd);
}

static int
disconnect_volume(int fd, const char *pool)
{
	close(fd);
	int err = 0;
	for (size_t i = 0; i < ARRAY_SIZE(handles); i++) {
		while (handles[i]) {
			int rc = release_handle(pool, &handles[i]);
			if (rc) {
				if (!err)
					err = rc;
				forget(&handles[i]);
			}
		}
	}
	return (err || read_only ? err : zfs_fskit_sync(pool));
}

static int
serve(const char *pool, uint64_t guid)
{
	struct sockaddr_un un;
	int err = fsr_address(&un);
	if (err)
		return (err);
	int server = socket(AF_UNIX, SOCK_STREAM, 0);
	if (server < 0)
		return (errno);
	/* Never unlink a pre-existing endpoint. */
	if (bind(server, (struct sockaddr *)&un, sizeof (un))) {
		err = errno;
		close(server);
		return (err);
	}
	struct stat bound, current;
	if (lstat(un.sun_path, &bound) || !S_ISSOCK(bound.st_mode)) {
		close(server);
		return (EIO);
	}
	void *data = malloc(FSR_MAX_IO);
	struct pollfd fds[2] = { {server, POLLIN, 0}, {-1, POLLIN, 0} };
	if (!data || listen(server, 4)) {
		err = data ? errno : ENOMEM;
		goto out;
	}
	printf("Serving zfs://localhost/%s\n", pool);
	fflush(stdout);
	/* Keep serving an existing mount until its last handle is released.
	 * A stop request closes admission before exporting the pool. */
	while (!stopping || fds[1].fd >= 0) {
		if (stopping && fds[0].fd >= 0) {
			close(server);
			server = fds[0].fd = -1;
		}
		if (poll(fds, 2, 250) < 0) {
			if (errno == EINTR)
				continue;
			err = errno;
			break;
		}
		if (fds[1].revents && process(fds[1].fd, pool, data)) {
			err = disconnect_volume(fds[1].fd, pool);
			fds[1].fd = -1;
			if (err)
				break;
		}
		if (fds[0].revents && !stopping) {
			int fd = accept(server, NULL, NULL);
			if (fd < 0) {
				if (errno == EINTR)
					continue;
				err = errno;
				break;
			}
			if (handshake(fd, pool, guid, fds[1].fd >= 0) < 0)
				close(fd);
			else
				fds[1].fd = fd;
		}
	}
out:
	if (fds[1].fd >= 0) {
		int close_err = disconnect_volume(fds[1].fd, pool);
		if (!err)
			err = close_err;
	}
	if (server >= 0)
		close(server);
	if (!lstat(un.sun_path, &current) && S_ISSOCK(current.st_mode) &&
	    current.st_dev == bound.st_dev && current.st_ino == bound.st_ino)
		unlink(un.sun_path);
	free(data);
	return (err);
}

static int
create_image(const char *path)
{
	if (*path != '/' || !strncmp(path, "/dev/", 5))
		return (EINVAL);
	int flags = O_CREAT | O_EXCL | O_CLOEXEC | O_RDWR;
#ifdef O_NOFOLLOW_ANY
	flags |= O_NOFOLLOW_ANY;
#else
	flags |= O_NOFOLLOW;
#endif
	int fd = open(path, flags, 0600);
	if (fd < 0)
		return (errno);
	int err = ftruncate(fd, 128 * 1024 * 1024) ? errno : 0;
	if (close(fd) && !err)
		err = errno;
	return (err);
}

static int
show_vdev(nvlist_t *node, int level)
{
	const char *type, *path;
	uint64_t *values;
	uint_t n;
	nvlist_t **children;
	if (nvlist_lookup_string(node, ZPOOL_CONFIG_TYPE, &type) ||
	    nvlist_lookup_uint64_array(node, ZPOOL_CONFIG_VDEV_STATS, &values,
	    &n) || n * sizeof (*values) < sizeof (vdev_stat_t))
		return (EINVAL);
	vdev_stat_t *vs = (vdev_stat_t *)values;
	if (nvlist_lookup_string(node, ZPOOL_CONFIG_PATH, &path))
		path = "";
	const char *state = "UNHEALTHY";
	if (vs->vs_state == VDEV_STATE_HEALTHY)
		state = "ONLINE";
	else if (vs->vs_state == VDEV_STATE_DEGRADED)
		state = "DEGRADED";
	if (disk_fds && !strcmp(type, VDEV_TYPE_DISK) &&
	    !strcmp(path, ZFS_FSKIT_DISK_MISSING_PATH)) {
		path = "-";
		state = "UNAVAIL";
	}
	printf("%*s%s %s %s read=%llu write=%llu checksum=%llu\n", level,
	    "", type, path, state, (unsigned long long)vs->vs_read_errors,
	    (unsigned long long)vs->vs_write_errors,
	    (unsigned long long)vs->vs_checksum_errors);
	uint64_t ashift;
	if (level == 2 && !nvlist_lookup_uint64(node, ZPOOL_CONFIG_ASHIFT,
	    &ashift))
		printf("    ashift=%llu\n", (unsigned long long)ashift);
	if (!level && !nvlist_lookup_uint64_array(node, ZPOOL_CONFIG_SCAN_STATS,
	    &values, &n) && n * sizeof (*values) >= sizeof (pool_scan_stat_t)) {
		const pool_scan_stat_t *scan = (const pool_scan_stat_t *)values;
		if (scan->pss_func == POOL_SCAN_SCRUB ||
		    scan->pss_func == POOL_SCAN_RESILVER) {
			printf("scan %s %s errors=%llu processed=%llu\n",
			    scan->pss_func == POOL_SCAN_SCRUB ? "scrub" : "resilver",
			    scan->pss_state == DSS_FINISHED ? "finished" :
			    scan->pss_state == DSS_SCANNING ? "in progress" :
			    "incomplete", (unsigned long long)scan->pss_errors,
			    (unsigned long long)scan->pss_processed);
		}
	}
	if (!nvlist_lookup_nvlist_array(node, ZPOOL_CONFIG_CHILDREN,
	    &children, &n)) {
		for (uint_t i = 0; i < n; i++) {
			int err = show_vdev(children[i], level + 2);
			if (err)
				return (err);
		}
	}
	return (0);
}

static int
run(const char *op, const char *pool, const char *const *paths, char **extra,
    uint64_t bytes)
{
	int err;
	uint64_t guid;
	if (pool_namecheck(pool, NULL, NULL))
		return (EINVAL);
	if (disk_fds) {
		err = fskit_pool_open_disks(pool, paths, disk_fds,
		    !strcmp(op, "create"), read_only);
	} else if (!strcmp(op, "recover")) {
		const char *survivors[FSKIT_POOL_VDEVS];
		int missing = 0;
		for (int i = 0; i < FSKIT_POOL_VDEVS; i++) {
			survivors[i] = paths[i];
			if (!strcmp(paths[i], "-")) {
				survivors[i] = NULL;
				missing++;
			}
		}
		if (missing != 1)
			return (EINVAL);
		if (bytes)
			return (fskit_pool_recover_sized(pool, survivors, extra[0],
			    bytes));
		err = create_image(extra[0]);
		return (err ? err : fskit_pool_recover(pool, survivors, extra[0]));
	} else if (!strcmp(op, "create")) {
		for (int i = 0; i < FSKIT_POOL_VDEVS; i++) {
			struct stat st;
			if (paths[i][0] != '/')
				return (EINVAL);
			if (!lstat(paths[i], &st))
				return (EEXIST);
			if (errno != ENOENT)
				return (errno);
			for (int j = 0; j < i; j++)
				if (!strcmp(paths[i], paths[j]))
					return (EEXIST);
		}
		if (bytes) {
			err = fskit_pool_create_sized(pool, paths, bytes);
		} else {
			for (int i = 0; i < FSKIT_POOL_VDEVS; i++)
				if ((err = create_image(paths[i])))
					return (err);
			err = fskit_pool_create(pool, paths);
		}
	} else if (read_only) {
		err = fskit_pool_import_readonly(pool, paths);
	} else {
		err = fskit_pool_import(pool, paths);
	}
	if (err)
		return (err);
	err = fskit_pool_guid(pool, &guid);
	if (!err && !strcmp(op, "serve")) {
		err = serve(pool, guid);
	} else if (!err && !strcmp(op, "status")) {
		nvlist_t *config = NULL, *root;
		err = fskit_pool_status(pool, &config);
		if (!err)
			err = nvlist_lookup_nvlist(config, ZPOOL_CONFIG_VDEV_TREE,
			    &root);
		if (!err) {
			printf("%s guid=%llu RAIDZ1\n", pool, (unsigned long long)guid);
			err = show_vdev(root, 0);
		}
		uint64_t avail, used, free_objs, used_objs;
		if (!err)
			err = zfs_fskit_statfs(pool, &avail, &used, &free_objs,
			    &used_objs);
		if (!err)
			printf("dataset available_bytes=%llu used_bytes=%llu\n",
			    (unsigned long long)avail, (unsigned long long)used);
		nvlist_free(config);
	} else if (!err && !strcmp(op, "snapshot")) {
		err = fskit_pool_snapshot(pool, extra[0]);
	} else if (!err && !strcmp(op, "scrub")) {
		err = fskit_pool_scrub(pool);
		if (!err)
			err = fskit_pool_wait(pool, ZPOOL_WAIT_SCRUB);
	} else if (!err && !strcmp(op, "replace")) {
		err = bytes ? 0 : create_image(extra[1]);
		if (!err)
			err = fskit_pool_replace_sized(pool, paths[extra[0][0] - '1'],
			    extra[1], bytes);
		if (!err)
			err = fskit_pool_wait(pool, ZPOOL_WAIT_RESILVER);
	}
	int export_err = fskit_pool_export(pool);
	return (err ? err : export_err);
}

/* No path or executable is accepted as a disk capability. Recheck the
 * inherited device descriptors and claims under the service UID. */
static int
disk_request(int argc, char **argv)
{
	bool image = !strcmp(argv[1], "--virtual-fds");
	if (argc != 12 && argc != 13)
		return (EINVAL);
	const char *op = argv[2];
	bool serving = !strcmp(op, "serve") || !strcmp(op, "serve-ro");
	bool create = !strcmp(op, "create-confirmed");
	bool snapshot = !strcmp(op, "snapshot");
	if (argc != 12 + snapshot ||
	    (!serving && !create && !snapshot && strcmp(op, "status") &&
	    strcmp(op, "scrub")) || pool_namecheck(argv[3], NULL, NULL))
		return (EINVAL);
	read_only = !strcmp(op, "status") || !strcmp(op, "serve-ro");
	fskit_disk_t set[FSKIT_DISKS], again[FSKIT_DISKS];
	int fds[FSKIT_DISKS];
	const char *paths[FSKIT_DISKS];
	for (int i = 0; i < FSKIT_DISKS; i++) {
		if (!strcmp(argv[i + 4], "-")) {
			if (!read_only || strcmp(argv[i + 8], "-1"))
				return (EINVAL);
			fds[i] = -1;
			continue;
		}
		char *end;
		long n = strtol(argv[i + 8], &end, 10);
		if (n < 3 || n > INT_MAX || *end)
			return (EINVAL);
		fds[i] = (int)n;
	}
	int err = fskit_disk_resolve(argv + 4, image, true, read_only, set);
	if (err)
		return (err);
	for (int i = 0; i < FSKIT_DISKS; i++) {
		if ((err = fskit_disk_check(&set[i], fds[i], read_only)) != 0)
			return (err);
		if (fds[i] >= 0 && fcntl(fds[i], F_SETFD, FD_CLOEXEC))
			return (errno);
		paths[i] = set[i].omitted ? NULL : set[i].path;
	}
	if (serving) {
		struct sigaction sa = { .sa_handler = terminate_service };
		sigemptyset(&sa.sa_mask);
		if (sigaction(SIGTERM, &sa, NULL) || sigaction(SIGINT, &sa, NULL))
			return (errno);
	}
	err = fskit_disk_claim(set);
	if (!err)
		err = fskit_disk_resolve(argv + 4, image, true, read_only, again);
	for (int i = 0; i < FSKIT_DISKS && !err; i++) {
		if (set[i].parent != again[i].parent ||
		    set[i].partition != again[i].partition)
			err = ENODEV;
		else
			err = fskit_disk_check(&again[i], fds[i], read_only);
	}
	if (!err && stopping)
		err = EINTR;
	if (!err && !(err = fskit_pool_init())) {
		disk_fds = fds;
		err = run(create ? "create" : serving ? "serve" : op,
		    argv[3], paths, argv + 12, 0);
		fskit_pool_fini();
		disk_fds = NULL;
	}
	for (int i = 0; i < FSKIT_DISKS; i++)
		if (fds[i] >= 0)
			close(fds[i]);
	fskit_disk_release();
	return (err);
}

int
main(int argc, char **argv)
{
	umask(077);
	if (!geteuid() || geteuid() != getuid()) {
		fprintf(stderr, "Run as an ordinary user.\n");
		return (1);
	}
	const char *op = argc > 1 ? argv[1] : "";
	if (!strcmp(op, "--disk-fds") || !strcmp(op, "--virtual-fds")) {
		int rc = disk_request(argc, argv);
		if (rc)
			fprintf(stderr, "disk pool: %s (%d)\n", strerror(rc), rc);
		return (rc ? 1 : 0);
	}
	uint64_t bytes = 0;
	read_only = !strcmp(op, "serve-ro") || !strcmp(op, "status");
	if (!strcmp(op, "serve-ro"))
		op = "serve";
	if (!strcmp(op, "create-sized") || !strcmp(op, "replace-sized") ||
	    !strcmp(op, "recover-sized")) {
		const char *size = argv[argc - 1];
		errno = 0;
		unsigned long long mib = strtoull(size, NULL, 10);
		if (!*size || strspn(size, "0123456789") != strlen(size) ||
		    errno || mib < 64 || mib > (INT64_MAX >> 20)) {
			fprintf(stderr, "Expected a decimal size in MiB (at least 64)\n");
			return (2);
		}
		bytes = (uint64_t)mib << 20;
		op = !strcmp(op, "create-sized") ? "create" :
		    !strcmp(op, "replace-sized") ? "replace" : "recover";
		argc--;
	}
	if (!((argc == 7 && (!strcmp(op, "create") ||
	    !strcmp(op, "serve") || !strcmp(op, "status") ||
	    !strcmp(op, "scrub"))) ||
	    (argc == 8 && (!strcmp(op, "snapshot") ||
	    !strcmp(op, "recover"))) ||
	    (argc == 9 && !strcmp(op, "replace") && strlen(argv[7]) == 1 &&
	    argv[7][0] >= '1' && argv[7][0] <= '4'))) {
		fprintf(stderr, "usage: %s <create|serve|serve-ro|status|scrub|"
		    "snapshot|replace|recover> POOL IMAGE1 IMAGE2 IMAGE3 IMAGE4 "
		    "[SNAP | SLOT NEW | NEW]\n"
		    "Append -sized to create, replace or recover and supply the "
		    "size in MiB as the final argument for reserved images.\n",
		    argv[0]);
		return (2);
	}
	if (!strcmp(op, "serve")) {
		struct sigaction sa = { .sa_handler = terminate_service };
		sigemptyset(&sa.sa_mask);
		if (sigaction(SIGTERM, &sa, NULL) || sigaction(SIGINT, &sa, NULL))
			return (1);
	}
	int err = fskit_pool_init();
	if (!err) {
		err = run(op, argv[2], (const char *const *)&argv[3], argv + 7,
		    bytes);
		fskit_pool_fini();
	}
	if (err)
		fprintf(stderr, "%s: %s (%d)\n", argv[1], strerror(err), err);
	return (err ? 1 : 0);
}
