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
} fskit_disk_t;

/* Resolve all UUIDs in the live IORegistry. There is no path fallback. */
int fskit_disk_resolve(char *const *, bool, bool, fskit_disk_t *);
int fskit_disk_check(const fskit_disk_t *, int);
int fskit_disk_claim(const fskit_disk_t *);
void fskit_disk_release(void);
#endif
