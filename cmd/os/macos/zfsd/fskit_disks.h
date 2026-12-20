/* SPDX-License-Identifier: CDDL-1.0 */
#ifndef FSKIT_DISKS_H
#define FSKIT_DISKS_H
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

#define FSKIT_DISKS 4
typedef struct fskit_disk {
	char path[64];
	uint64_t partition;
	uint64_t parent;
	dev_t device;
	int fd;
	bool omitted;
} fskit_disk_t;

/* Resolve UUIDs in the live IORegistry. For read-only requests, one slot may
 * be explicitly omitted with "-". Every supplied UUID must resolve. */
int fskit_disk_resolve(char *const *refs, bool image, bool opened,
    bool read_only, fskit_disk_t *set);
int fskit_disk_check(const fskit_disk_t *media, int fd, bool read_only);
int fskit_disk_claim(const fskit_disk_t *);
void fskit_disk_release(void);
#endif
