// SPDX-License-Identifier: CDDL-1.0
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "fskit_client.h"
#include "fskit_rpc.h"

#define REQUIRE(x) do { if (!(x)) { \
	fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #x); \
	exit(1); \
} } while (0)
#define EXPECT(x, e) do { int rc = (x); if (rc != (e)) { \
	fprintf(stderr, "%s:%d: %s returned %d (%s), expected %d\n", \
	    __FILE__, __LINE__, #x, rc, strerror(rc), (e)); \
	exit(1); \
} } while (0)

static const char pool[] = "fskit_lab";
static unsigned char expected[2 * FSR_MAX_IO + 19], got[sizeof (expected)];

/* Distinguish invalid versions, handshake framing, and overlong I/O on
 * a valid, authenticated connection. No payload follows the oversized write. */
static void
test_handshake(uint64_t guid)
{
	struct sockaddr_un un;
	EXPECT(fsr_address(&un), 0);
	for (int i = 0; i < 3; i++) {
		int fd = socket(AF_UNIX, SOCK_STREAM, 0);
		REQUIRE(fd >= 0);
		REQUIRE(!connect(fd, (struct sockaddr *)&un, sizeof (un)));
		EXPECT(fsr_check_peer(fd), 0);
		fsr_request_t q = { .op = FSR_OPEN, .value = guid,
		    .version = i == 0 ? 0 : FSR_VERSION,
		    .length = i == 1 ? 1 : 0 };
		strlcpy(q.name, pool, sizeof (q.name));
		fsr_reply_t p;
		EXPECT(fsr_send(fd, &q, sizeof (q)), 0);
		EXPECT(fsr_recv(fd, &p, sizeof (p)), 0);
		REQUIRE(p.error == (i == 2 ? 0 : EPROTO));
		if (i == 2) {
			q.op = FSR_WRITE;
			q.length = FSR_MAX_IO + 1;
			EXPECT(fsr_send(fd, &q, sizeof (q)), 0);
			EXPECT(fsr_recv(fd, &p, sizeof (p)), ECONNRESET);
		}
		close(fd);
	}
}

int
main(int argc, char **argv)
{
	REQUIRE(argc == 2);
	uint64_t guid, root, obj, dir, a, b, c, d;
	size_t actual;
	zfs_fskit_remote_t *r, *other;
	zfs_item_attrs_t attr;
	zfs_dirent_t ent;
	EXPECT(zfs_fskit_remote_probe("unknown", &guid), ENOENT);
	EXPECT(zfs_fskit_remote_probe(pool, &guid), 0);
	REQUIRE(guid);
	test_handshake(guid);
	EXPECT(zfs_fskit_remote_open(pool, guid ^ 1, &r), ESTALE);
	EXPECT(zfs_fskit_remote_open(pool, guid, &r), 0);
	EXPECT(zfs_fskit_remote_open(pool, guid, &other), EBUSY);
	EXPECT(zfs_fskit_remote_statfs(r, &a, &b, &c, &d), 0);
	REQUIRE(a && b && c && d);
	EXPECT(zfs_fskit_remote_getattr(r, 1, &attr), ESTALE);
	EXPECT(zfs_fskit_remote_root_obj(r, &root), 0);
	EXPECT(zfs_fskit_remote_getattr(r, root, &attr), 0);
	REQUIRE(S_ISDIR(attr.mode));
	EXPECT(zfs_fskit_remote_lookup(r, root, "../bad", &obj), EINVAL);
	for (size_t i = 0; i < sizeof (expected); i++)
		expected[i] = (unsigned char)(i * 13 + i / 123);
	if (!strcmp(argv[1], "write")) {
		EXPECT(zfs_fskit_remote_create(r, root, "folder", S_IFDIR | 0700,
		    getuid(), getgid(), &dir), 0);
		EXPECT(zfs_fskit_remote_create(r, dir, "part", S_IFREG | 0600,
		    getuid(), getgid(), &obj), 0);
		EXPECT(zfs_fskit_remote_lookup(r, dir, "..", &a), 0);
		REQUIRE(a == root);
		EXPECT(zfs_fskit_remote_link(r, obj, dir, "hard"), 0);
		EXPECT(zfs_fskit_remote_lookup(r, dir, "hard", &a), 0);
		REQUIRE(a == obj);
		EXPECT(zfs_fskit_remote_unlink(r, dir, "hard", obj, false), 0);
		char target[FSR_MAX_LINK];
		EXPECT(zfs_fskit_remote_symlink(r, dir, "soft", "../data",
		    getuid(), getgid(), &a), 0);
		EXPECT(zfs_fskit_remote_readlink(r, a, target, 4), ERANGE);
		EXPECT(zfs_fskit_remote_readlink(r, a, target, sizeof (target)), 0);
		REQUIRE(!strcmp(target, "../data"));
		EXPECT(zfs_fskit_remote_unlink(r, dir, "soft", a, false), 0);
		EXPECT(zfs_fskit_remote_reclaim(r, a), 0);
		EXPECT(zfs_fskit_remote_write(r, obj, -1, 1, expected, &actual),
		    EINVAL);
		EXPECT(zfs_fskit_remote_write(r, obj, 0, sizeof (expected),
		    expected, &actual), 0);
		REQUIRE(actual == sizeof (expected));
		EXPECT(zfs_fskit_remote_truncate(r, obj, sizeof (expected) + 32), 0);
		EXPECT(zfs_fskit_remote_read(r, obj, sizeof (expected), 33, got,
		    &actual), 0);
		REQUIRE(actual == 32 && !memcmp(got, (char[32]){0}, 32));
		EXPECT(zfs_fskit_remote_truncate(r, obj, sizeof (expected)), 0);
		EXPECT(zfs_fskit_remote_rename(r, dir, "part", obj, root, "data",
		    0, false), 0);
		EXPECT(zfs_fskit_remote_unlink(r, root, "folder", dir, true), 0);
		EXPECT(zfs_fskit_remote_reclaim(r, dir), 0);
		EXPECT(zfs_fskit_remote_getattr(r, dir, &attr), ESTALE);
		EXPECT(zfs_fskit_remote_reclaim(r, obj), 0);
		EXPECT(zfs_fskit_remote_getattr(r, obj, &attr), ESTALE);
	} else {
		REQUIRE(!strcmp(argv[1], "verify"));
	}
	EXPECT(zfs_fskit_remote_lookup(r, root, "data", &obj), 0);
	EXPECT(zfs_fskit_remote_readdir_next(r, root, 0, &ent, &attr), 0);
	REQUIRE(!strcmp(ent.name, "data") && ent.obj_id == obj);
	REQUIRE(attr.size == sizeof (expected) && attr.uid == getuid());
	EXPECT(zfs_fskit_remote_readdir_next(r, root, ent.next_cookie, &ent,
	    NULL), ENOENT);
	EXPECT(zfs_fskit_remote_read(r, obj, 0, sizeof (got), got, &actual), 0);
	REQUIRE(actual == sizeof (expected) && !memcmp(got, expected, actual));
	EXPECT(zfs_fskit_remote_sync(r), 0);
	zfs_fskit_remote_close(r);
	printf("remote %s OK (%zu bytes)\n", argv[1], actual);
	return (0);
}
