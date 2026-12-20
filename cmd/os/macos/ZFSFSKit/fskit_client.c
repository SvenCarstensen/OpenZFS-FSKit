// SPDX-License-Identifier: CDDL-1.0
#define FSKIT_NO_POSIX_WRAPPER
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "fskit_client.h"
#include "fskit_rpc.h"

struct zfs_fskit_remote {
	int fd;
	bool read_only;
	pthread_mutex_t lock;
};

static int
exchange(zfs_fskit_remote_t *r, fsr_request_t *q, fsr_reply_t *p,
    const void *src, void *dst)
{
	q->version = FSR_VERSION;
	pthread_mutex_lock(&r->lock);
	int err = r->fd < 0 ? ESTALE : fsr_send(r->fd, q, sizeof (*q));
	if (!err && src)
		err = fsr_send(r->fd, src, q->length);
	if (!err)
		err = fsr_recv(r->fd, p, sizeof (*p));
	if (!err && (p->version != FSR_VERSION || p->error > ELAST ||
	    ((dst || q->op == FSR_WRITE) && p->value[0] > q->length)))
		err = EPROTO;
	if (!err && !p->error && dst)
		err = fsr_recv(r->fd, dst, p->value[0]);
	if (err && r->fd >= 0) {
		close(r->fd);
		r->fd = -1;
	}
	pthread_mutex_unlock(&r->lock);
	return (err ? err : (int)p->error);
}

bool
zfs_fskit_remote_readonly(const zfs_fskit_remote_t *r)
{
	return (r->read_only);
}

void
zfs_fskit_remote_close(zfs_fskit_remote_t *r)
{
	if (r) {
		if (r->fd >= 0)
			close(r->fd);
		pthread_mutex_destroy(&r->lock);
		free(r);
	}
}

static int
begin(const char *pool, uint64_t *guid, zfs_fskit_remote_t **out, bool *read_only)
{
	fsr_request_t q = { .op = out ? FSR_OPEN : FSR_PROBE, .value = *guid };
	fsr_reply_t p;
	struct sockaddr_un un;
	if (strlcpy(q.name, pool, sizeof (q.name)) >= sizeof (q.name))
		return (ENAMETOOLONG);
	int err = fsr_address(&un);
	if (err)
		return (err);
	zfs_fskit_remote_t *r = calloc(1, sizeof (*r));
	if (!r)
		return (ENOMEM);
	if ((err = pthread_mutex_init(&r->lock, NULL))) {
		free(r);
		return (err);
	}
	r->fd = socket(AF_UNIX, SOCK_STREAM, 0);
	if (r->fd < 0 || connect(r->fd, (struct sockaddr *)&un, sizeof (un)))
		err = errno;
	if (!err)
		err = fsr_check_peer(r->fd);
	if (!err)
		err = exchange(r, &q, &p, NULL, NULL);
	if (!err && p.value[1] > 1)
		err = EPROTO;
	if (!err && (!p.value[0] || (out && *guid != p.value[0])))
		err = ESTALE;
	if (!err) {
		*guid = p.value[0];
		r->read_only = p.value[1] != 0;
		if (read_only)
			*read_only = r->read_only;
	}
	if (out && !err)
		*out = r;
	else
		zfs_fskit_remote_close(r);
	return (err);
}

int
zfs_fskit_remote_probe(const char *pool, uint64_t *guid)
{
	*guid = 0;
	return (begin(pool, guid, NULL, NULL));
}

int
zfs_fskit_remote_probe_access(const char *pool, uint64_t *guid, bool *read_only)
{
	*guid = 0;
	*read_only = true;
	return (begin(pool, guid, NULL, read_only));
}

int
zfs_fskit_remote_open(const char *pool, uint64_t guid, zfs_fskit_remote_t **out)
{
	*out = NULL;
	return (begin(pool, &guid, out, NULL));
}

static int
request(zfs_fskit_remote_t *r, fsr_request_t q, const char *name,
    const char *other, fsr_reply_t *p)
{
	fsr_reply_t discarded;
	if ((name && strlcpy(q.name, name, sizeof (q.name)) >= sizeof (q.name)) ||
	    (other && strlcpy(q.other, other, sizeof (q.other)) >= sizeof (q.other)))
		return (ENAMETOOLONG);
	return (exchange(r, &q, p ? p : &discarded, NULL, NULL));
}

int
zfs_fskit_remote_root_obj(zfs_fskit_remote_t *r, uint64_t *obj)
{
	fsr_reply_t p;
	int err = request(r, (fsr_request_t){ .op = FSR_ROOT }, NULL, NULL, &p);
	if (!err)
		*obj = p.value[0];
	return (err);
}

int
zfs_fskit_remote_statfs(zfs_fskit_remote_t *r, uint64_t *avail, uint64_t *used,
    uint64_t *freeobjs, uint64_t *objects)
{
	fsr_reply_t p;
	int err = request(r, (fsr_request_t){ .op = FSR_STATFS }, NULL, NULL, &p);
	if (!err) {
		*avail = p.value[0];
		*used = p.value[1];
		*freeobjs = p.value[2];
		*objects = p.value[3];
	}
	return (err);
}

int
zfs_fskit_remote_getattr(zfs_fskit_remote_t *r, uint64_t obj, zfs_item_attrs_t *a)
{
	fsr_reply_t p;
	fsr_request_t q = { .op = FSR_GETATTR, .obj = obj };
	int err = request(r, q, NULL, NULL, &p);
	if (!err)
		*a = p.attr;
	return (err);
}

int
zfs_fskit_remote_lookup(zfs_fskit_remote_t *r, uint64_t dir, const char *name,
    uint64_t *obj)
{
	fsr_reply_t p;
	fsr_request_t q = { .op = FSR_LOOKUP, .obj = dir };
	int err = request(r, q, name, NULL, &p);
	if (!err)
		*obj = p.value[0];
	return (err);
}

int
zfs_fskit_remote_readdir_next(zfs_fskit_remote_t *r, uint64_t dir, uint64_t cookie,
    zfs_dirent_t *ent, zfs_item_attrs_t *a)
{
	fsr_reply_t p;
	fsr_request_t q = { .op = FSR_READDIR, .obj = dir, .value = cookie };
	int err = request(r, q, NULL, NULL, &p);
	if (!err) {
		if (!memchr(p.dirent.name, 0, sizeof (p.dirent.name)))
			return (EPROTO);
		*ent = p.dirent;
		if (a)
			*a = p.attr;
	}
	return (err);
}

int
zfs_fskit_remote_create(zfs_fskit_remote_t *r, uint64_t dir, const char *name,
    uint32_t mode, uint32_t uid, uint32_t gid, uint64_t *obj)
{
	/* Ownership always derives from the service's local credentials. */
	(void) uid;
	(void) gid;
	fsr_reply_t p;
	fsr_request_t q = { .op = FSR_CREATE, .obj = dir, .flags = mode };
	int err = request(r, q, name, NULL, &p);
	if (!err)
		*obj = p.value[0];
	return (err);
}

int
zfs_fskit_remote_symlink(zfs_fskit_remote_t *r, uint64_t dir, const char *name,
    const char *target, uint32_t uid, uint32_t gid, uint64_t *obj)
{
	(void) uid;
	(void) gid;
	size_t len = strnlen(target, FSR_MAX_LINK);
	if (len == FSR_MAX_LINK)
		return (ENAMETOOLONG);
	fsr_request_t q = { .op = FSR_SYMLINK, .obj = dir, .length = len + 1 };
	if (strlcpy(q.name, name, sizeof (q.name)) >= sizeof (q.name))
		return (ENAMETOOLONG);
	fsr_reply_t p;
	int err = exchange(r, &q, &p, target, NULL);
	if (!err)
		*obj = p.value[0];
	return (err);
}

int
zfs_fskit_remote_readlink(zfs_fskit_remote_t *r, uint64_t obj, char *target,
    size_t capacity)
{
	if (!capacity)
		return (ERANGE);
	fsr_request_t q = { .op = FSR_READLINK, .obj = obj,
	    .length = capacity < FSR_MAX_LINK ? capacity : FSR_MAX_LINK };
	fsr_reply_t p;
	int err = exchange(r, &q, &p, NULL, target);
	if (!err && (!p.value[0] || target[p.value[0] - 1]))
		return (EPROTO);
	return (err);
}

int
zfs_fskit_remote_link(zfs_fskit_remote_t *r, uint64_t obj, uint64_t dir,
    const char *name)
{
	fsr_request_t q = { .op = FSR_LINK, .obj = obj, .value = dir };
	return (request(r, q, name, NULL, NULL));
}

static int
transfer(zfs_fskit_remote_t *r, uint64_t obj, off_t off, size_t length,
    const char *src, char *dst, size_t *actual)
{
	*actual = 0;
	if (off < 0 || length > (uint64_t)(INT64_MAX - off))
		return (EINVAL);
	while (*actual < length) {
		size_t n = length - *actual;
		fsr_request_t q = { .op = src ? FSR_WRITE : FSR_READ,
		    .obj = obj, .value = off + *actual,
		    .length = n > FSR_MAX_IO ? FSR_MAX_IO : n };
		fsr_reply_t p;
		int err = exchange(r, &q, &p, src ? src + *actual : NULL,
		    dst ? dst + *actual : NULL);
		if (err)
			return (*actual ? 0 : err);
		*actual += p.value[0];
		if (p.value[0] < q.length)
			break;
	}
	return (0);
}

int
zfs_fskit_remote_read(zfs_fskit_remote_t *r, uint64_t obj, off_t off, size_t len,
    void *buf, size_t *actual)
{
	return (transfer(r, obj, off, len, NULL, buf, actual));
}

int
zfs_fskit_remote_write(zfs_fskit_remote_t *r, uint64_t obj, off_t off, size_t len,
    const void *buf, size_t *actual)
{
	return (transfer(r, obj, off, len, buf, NULL, actual));
}

int
zfs_fskit_remote_truncate(zfs_fskit_remote_t *r, uint64_t obj, uint64_t size)
{
	fsr_request_t q = { .op = FSR_TRUNCATE, .obj = obj, .value = size };
	return (request(r, q, NULL, NULL, NULL));
}

int
zfs_fskit_remote_unlink(zfs_fskit_remote_t *r, uint64_t dir, const char *name,
    uint64_t expected, bool is_dir)
{
	fsr_request_t q = { .op = FSR_UNLINK, .obj = dir, .value = expected,
	    .flags = is_dir };
	return (request(r, q, name, NULL, NULL));
}

int
zfs_fskit_remote_rename(zfs_fskit_remote_t *r, uint64_t dir, const char *name,
    uint64_t obj, uint64_t target, const char *other, uint64_t expected, bool replace)
{
	fsr_request_t q = { .op = FSR_RENAME, .obj = dir, .value = obj,
	    .target = target, .expected = expected, .flags = replace };
	return (request(r, q, name, other, NULL));
}

int
zfs_fskit_remote_reclaim(zfs_fskit_remote_t *r, uint64_t obj)
{
	fsr_request_t q = { .op = FSR_RECLAIM, .obj = obj };
	return (request(r, q, NULL, NULL, NULL));
}

int
zfs_fskit_remote_sync(zfs_fskit_remote_t *r)
{
	return (request(r, (fsr_request_t){ .op = FSR_SYNC }, NULL, NULL, NULL));
}
