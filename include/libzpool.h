// SPDX-License-Identifier: CDDL-1.0
/*
 * CDDL HEADER START
 *
 * The contents of this file are subject to the terms of the
 * Common Development and Distribution License (the "License").
 * You may not use this file except in compliance with the License.
 *
 * You can obtain a copy of the license at usr/src/OPENSOLARIS.LICENSE
 * or https://opensource.org/licenses/CDDL-1.0.
 * See the License for the specific language governing permissions
 * and limitations under the License.
 *
 * When distributing Covered Code, include this CDDL HEADER in each
 * file and include the License file at usr/src/OPENSOLARIS.LICENSE.
 * If applicable, add the following below this CDDL HEADER, with the
 * fields enclosed by brackets "[]" replaced with your own identifying
 * information: Portions Copyright [yyyy] [name of copyright owner]
 *
 * CDDL HEADER END
 */
/*
 * Copyright (c) 2005, 2010, Oracle and/or its affiliates. All rights reserved.
 * Copyright 2011 Nexenta Systems, Inc.  All rights reserved.
 * Copyright (c) 2012, 2018 by Delphix. All rights reserved.
 * Copyright (c) 2012, Joyent, Inc. All rights reserved.
 */

#ifndef _LIBZPOOL_H
#define	_LIBZPOOL_H extern __attribute__((visibility("default")))

#include <sys/zfs_context.h>

#ifdef	__cplusplus
extern "C" {
#endif

extern char *vn_dumpdir;

_LIBZPOOL_H void kernel_init(int mode);
_LIBZPOOL_H void kernel_fini(void);

#ifdef FSKIT
/*
 * Supply descriptors for libzpool file I/O in an isolated userspace engine.
 * The callback returns an errno or transfers ownership of a descriptor.
 * Set before kernel_init() and clear only after kernel_fini().
 */
typedef int libzpool_file_open_t(const char *, int, int *);
_LIBZPOOL_H void kernel_set_file_open_hook(libzpool_file_open_t *);

#ifdef __APPLE__
#define	LIBZPOOL_DISK_ASHIFT	12

/* A raw GPT slice path and operations on its previously pinned descriptor. */
_LIBZPOOL_H boolean_t libzpool_disk_path(const char *);
_LIBZPOOL_H int libzpool_disk_geometry(int, uint64_t *, uint32_t *);
_LIBZPOOL_H int libzpool_disk_flush(int);
#endif

struct objset;
struct dmu_tx;
typedef void libzpool_zpl_create_t(struct objset *, nvlist_t *, struct dmu_tx *);
_LIBZPOOL_H void kernel_set_zpl_create_hook(libzpool_zpl_create_t *);
void libzpool_create_zpl(struct objset *, nvlist_t *, struct dmu_tx *);
#endif

struct spa;
_LIBZPOOL_H void show_pool_stats(struct spa *);
_LIBZPOOL_H int handle_tunable_option(const char *, boolean_t);

#ifdef	__cplusplus
}
#endif

#endif
