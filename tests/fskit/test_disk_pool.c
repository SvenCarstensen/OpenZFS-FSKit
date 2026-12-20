/* SPDX-License-Identifier: CDDL-1.0 */

#define	FSKIT_NO_POSIX_WRAPPER
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "disk_pool_stubs.h"
#include "fskit_pool.h"
#include "zfs_fskit.h"

#define	REQUIRE(condition) do {						\
	if (!(condition)) {						\
		fprintf(stderr, "%s:%d: %s\n",				\
		    __FILE__, __LINE__, #condition);			\
		exit(1);							\
	}								\
} while (0)

#define	CHECK(call, expected) do {					\
	int error = (call);						\
	if (error != (expected)) {					\
		fprintf(stderr, "%s:%d: %s returned %d (%s), expected %d\n", \
		    __FILE__, __LINE__, #call, error, strerror(error),	\
		    (expected));					\
		exit(1);							\
	}								\
} while (0)

_Static_assert(FSKIT_POOL_VDEVS == FSKIT_TEST_DISKS, "fixture disk count");

static const char pool[] = "fskit_disk_test";
static const char *const images[FSKIT_TEST_DISKS] = {
	"vdev-0.img", "vdev-1.img", "vdev-2.img", "vdev-3.img"
};
static const off_t image_size = 128 * 1024 * 1024;
static unsigned char payload[128 * 1024 + 11];

static void
check_status(const char *const paths[FSKIT_TEST_DISKS], size_t missing)
{
	nvlist_t *status, *root, **top, **leaves;
	uint_t count;
	uint64_t val;

	CHECK(fskit_pool_status(pool, &status), 0);
	CHECK(nvlist_lookup_nvlist(status, ZPOOL_CONFIG_VDEV_TREE, &root), 0);
	CHECK(nvlist_lookup_nvlist_array(root, ZPOOL_CONFIG_CHILDREN, &top,
	    &count), 0);
	REQUIRE(count == 1);
	CHECK(nvlist_lookup_uint64(top[0], ZPOOL_CONFIG_ASHIFT, &val), 0);
	REQUIRE(val == ZFS_FSKIT_DISK_ASHIFT);
	CHECK(nvlist_lookup_uint64(top[0], ZPOOL_CONFIG_NPARITY, &val), 0);
	REQUIRE(val == 1);
	CHECK(nvlist_lookup_nvlist_array(top[0], ZPOOL_CONFIG_CHILDREN, &leaves,
	    &count), 0);
	REQUIRE(count == FSKIT_TEST_DISKS);
	for (size_t i = 0; i < count; i++) {
		const char *type, *path;
		uint64_t *stats;
		uint_t nstats;

		CHECK(nvlist_lookup_string(leaves[i], ZPOOL_CONFIG_TYPE, &type), 0);
		REQUIRE(strcmp(type, VDEV_TYPE_DISK) == 0);
		CHECK(nvlist_lookup_string(leaves[i], ZPOOL_CONFIG_PATH, &path), 0);
		CHECK(nvlist_lookup_uint64_array(leaves[i], ZPOOL_CONFIG_VDEV_STATS,
		    &stats, &nstats), 0);
		REQUIRE(nstats > offsetof(vdev_stat_t, vs_state) / sizeof (uint64_t));
		const vdev_stat_t *vdev = (const vdev_stat_t *)stats;
		if (i == missing) {
			REQUIRE(strcmp(path, ZFS_FSKIT_DISK_MISSING_PATH) == 0);
			REQUIRE(vdev->vs_state < VDEV_STATE_DEGRADED);
		} else {
			REQUIRE(strcmp(path, paths[i]) == 0);
			REQUIRE(vdev->vs_state == VDEV_STATE_HEALTHY);
		}
	}
	nvlist_free(status);
}

static void
check_admission(const char *const paths[FSKIT_TEST_DISKS],
    const int fds[FSKIT_TEST_DISKS], int dirfd)
{
	int mismatched[] = { fds[0], fds[0], fds[2], fds[3] };
	int unregistered[] = { fds[0], dirfd, fds[2], fds[3] };
	const char *omission[] = { paths[0], NULL, paths[2], paths[3] };
	int three[] = { fds[0], -1, fds[2], fds[3] };

	CHECK(fskit_pool_create(pool, paths), EINVAL);
	CHECK(fskit_pool_open_disks(pool, paths, NULL, 1, 0), EINVAL);
	CHECK(fskit_pool_open_disks(pool, paths, fds, 1, 1), EINVAL);
	CHECK(fskit_pool_open_disks(pool, paths, mismatched, 1, 0), EPERM);
	CHECK(fskit_pool_open_disks(pool, paths, unregistered, 1, 0), EPERM);
	CHECK(fskit_pool_open_disks(pool, omission, three, 1, 0), EINVAL);
	CHECK(fskit_pool_open_disks(pool, omission, three, 0, 0), EINVAL);
	CHECK(fskit_pool_open_disks(pool, omission, fds, 0, 1), EINVAL);
	CHECK(fskit_pool_open_disks(pool, paths, three, 0, 1), EINVAL);
	const char *two_omissions[] = { NULL, NULL, paths[2], paths[3] };
	int two[] = { -1, -1, fds[2], fds[3] };
	CHECK(fskit_pool_open_disks(pool, two_omissions, two, 0, 1), EINVAL);
	REQUIRE(fskit_test_disk_write_requests() == 0);

	unsigned char sector[FSKIT_TEST_SECTOR_BYTES] = { 1 };
	const off_t offsets[] = { 0, image_size - sizeof (sector) };
	for (size_t i = 0; i < sizeof (offsets) / sizeof (offsets[0]); i++) {
		sector[0] = 1;
		REQUIRE(pwrite(fds[3], sector, sizeof (sector), offsets[i]) ==
		    sizeof (sector));
		uint64_t writes = fskit_test_disk_write_requests();
		CHECK(fskit_pool_open_disks(pool, paths, fds, 1, 0), EEXIST);
		REQUIRE(fskit_test_disk_write_requests() == writes);
		sector[0] = 0;
		REQUIRE(pwrite(fds[3], sector, sizeof (sector), offsets[i]) ==
		    sizeof (sector));
	}
}

static void
verify_payload(void)
{
	static unsigned char found[sizeof (payload)];
	uint64_t root, obj;
	size_t count;

	CHECK(zfs_fskit_root_obj(pool, &root), 0);
	CHECK(zfs_fskit_lookup(pool, root, "payload", &obj), 0);
	CHECK(zfs_fskit_read(pool, obj, 11, sizeof (found), found, &count), 0);
	REQUIRE(count == sizeof (found));
	REQUIRE(memcmp(found, payload, sizeof (payload)) == 0);
}

static void
write_payload(void)
{
	uint64_t root, obj;
	size_t count;

	for (size_t i = 0; i < sizeof (payload); i++)
		payload[i] = (unsigned char)(i % 251 + 1);
	CHECK(zfs_fskit_root_obj(pool, &root), 0);
	CHECK(zfs_fskit_create(pool, root, "payload", S_IFREG | 0600,
	    getuid(), getgid(), &obj), 0);
	CHECK(zfs_fskit_write(pool, obj, 11, sizeof (payload), payload, &count), 0);
	REQUIRE(count == sizeof (payload));
	CHECK(zfs_fskit_sync(pool), 0);
}

static void
verify_readonly(void)
{
	uint64_t root, obj;
	size_t count;

	verify_payload();
	CHECK(fskit_pool_snapshot(pool, "reject"), EROFS);
	CHECK(fskit_pool_scrub(pool), EROFS);
	CHECK(zfs_fskit_root_obj(pool, &root), 0);
	CHECK(zfs_fskit_lookup(pool, root, "payload", &obj), 0);
	CHECK(zfs_fskit_write(pool, obj, 0, sizeof (payload), payload, &count),
	    EROFS);
	CHECK(zfs_fskit_create(pool, root, "reject", S_IFREG | 0600,
	    getuid(), getgid(), &obj), EROFS);
}

static void
check_degraded(const char *const paths[FSKIT_TEST_DISKS],
    const int fds[FSKIT_TEST_DISKS])
{
	const size_t order[] = { 2, 0, 3, 1 };
	uint64_t writes = fskit_test_disk_write_requests();

	for (size_t missing = 0; missing < FSKIT_TEST_DISKS; missing++) {
		const char *partial[FSKIT_TEST_DISKS];
		int partial_fds[FSKIT_TEST_DISKS];
		for (size_t i = 0; i < FSKIT_TEST_DISKS; i++) {
			size_t slot = order[i];
			partial[i] = slot == missing ? NULL : paths[slot];
			partial_fds[i] = slot == missing ? -1 : fds[slot];
		}

		uint64_t reads = fskit_test_disk_read_requests(missing);
		CHECK(fskit_pool_open_disks(pool, partial, partial_fds, 0, 1), 0);
		check_status(paths, missing);
		verify_readonly();
		CHECK(fskit_pool_export(pool), 0);
		REQUIRE(fskit_test_disk_read_requests(missing) == reads);
		REQUIRE(fskit_test_disk_write_requests() == writes);
	}
}

int
main(int argc, char **argv)
{
	if (argc != 2) {
		fprintf(stderr, "usage: %s EMPTY_PRIVATE_TEST_DIRECTORY\n", argv[0]);
		return (2);
	}

	int dirfd = open(argv[1], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	struct stat st;
	REQUIRE(dirfd >= 0);
	REQUIRE(fstat(dirfd, &st) == 0 && st.st_uid == geteuid() &&
	    (st.st_mode & 077) == 0);

	const char *paths[FSKIT_TEST_DISKS];
	int fds[FSKIT_TEST_DISKS];
	for (size_t i = 0; i < FSKIT_TEST_DISKS; i++) {
		fds[i] = openat(dirfd, images[i], O_CREAT | O_EXCL | O_RDWR |
		    O_NOFOLLOW | O_CLOEXEC, 0600);
		REQUIRE(fds[i] >= 0);
		REQUIRE(ftruncate(fds[i], image_size) == 0);
		CHECK(fskit_test_disk_register(i, fds[i]), 0);
		/* Fail before using any device path if interposition is absent. */
		REQUIRE(fstat(fds[i], &st) == 0 && S_ISCHR(st.st_mode));
		paths[i] = fskit_test_disk_path(i);
	}

	CHECK(fskit_pool_init(), 0);
	check_admission(paths, fds, dirfd);
	CHECK(fskit_pool_open_disks(pool, paths, fds, 1, 0), 0);
	check_status(paths, FSKIT_TEST_DISKS);
	write_payload();
	CHECK(fskit_pool_snapshot(pool, "ready"), 0);
	CHECK(fskit_pool_scrub(pool), 0);
	CHECK(fskit_pool_wait(pool, ZPOOL_WAIT_SCRUB), 0);
	CHECK(fskit_pool_replace(pool, paths[0], paths[1]), ENOTSUP);
	CHECK(fskit_pool_export(pool), 0);
	CHECK(fskit_pool_open_disks(pool, paths, fds, 1, 0), EEXIST);

	fskit_test_disk_renumber();
	CHECK(fskit_pool_open_disks(pool, paths, fds, 0, 0), ENOENT);
	for (size_t i = 0; i < FSKIT_TEST_DISKS; i++)
		paths[i] = fskit_test_disk_path(i);
	const char *reordered[] = { paths[2], paths[1], paths[3], paths[0] };
	int reordered_fds[] = { fds[2], fds[1], fds[3], fds[0] };
	CHECK(fskit_pool_open_disks(pool, reordered, reordered_fds, 0, 0), 0);
	check_status(paths, FSKIT_TEST_DISKS);
	verify_payload();
	CHECK(fskit_pool_export(pool), 0);
	CHECK(fskit_pool_open_disks(pool, paths, fds, 0, 1), EACCES);

	for (size_t i = 0; i < FSKIT_TEST_DISKS; i++) {
		REQUIRE(close(fds[i]) == 0);
		fds[i] = openat(dirfd, images[i], O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
		REQUIRE(fds[i] >= 0);
	}
	CHECK(fskit_pool_open_disks(pool, paths, fds, 0, 0), EACCES);
	uint64_t writes = fskit_test_disk_write_requests();
	CHECK(fskit_pool_open_disks(pool, paths, fds, 0, 1), 0);
	check_status(paths, FSKIT_TEST_DISKS);
	verify_readonly();
	CHECK(fskit_pool_export(pool), 0);
	REQUIRE(fskit_test_disk_write_requests() == writes);
	check_degraded(paths, fds);
	fskit_pool_fini();

	for (size_t i = 0; i < FSKIT_TEST_DISKS; i++)
		REQUIRE(close(fds[i]) == 0);
	REQUIRE(close(dirfd) == 0);
	puts("FSKit pinned raw RAIDZ1 pool passed on simulated 4 KiB devices.");
	return (0);
}
