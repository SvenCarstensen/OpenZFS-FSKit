// SPDX-License-Identifier: CDDL-1.0
#define FSKIT_NO_POSIX_WRAPPER
#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include <unistd.h>
#include "fskit_rpc.h"

#ifndef FSKIT_APP_GROUP
#define FSKIT_APP_GROUP "group.org.openzfsonosx.fskit"
#endif

/* Neither the host nor the path in a mount URL can select the endpoint. */
int
fsr_address(struct sockaddr_un *un)
{
	@autoreleasepool {
		if (geteuid() == 0 || getuid() != geteuid())
			return (EPERM);
		NSString *path = nil;
#ifndef FSKIT_EXTENSION
		/* Non-sandboxed integration tests with an isolated endpoint. */
		const char *test = getenv("ZFS_FSKIT_SOCKET");
		if (test)
			path = [NSString stringWithUTF8String:test];
		else
#endif
		{
			NSURL *group = [[NSFileManager defaultManager]
			    containerURLForSecurityApplicationGroupIdentifier:
			    @FSKIT_APP_GROUP];
			if (!group)
				return (EACCES);
			NSString *dir = [group.path stringByAppendingPathComponent:@"zfs"];
#ifndef FSKIT_EXTENSION
			if (mkdir(dir.fileSystemRepresentation, 0700) && errno != EEXIST)
				return (errno);
#endif
			path = [dir stringByAppendingPathComponent:@"s"];
		}
		if (!path.isAbsolutePath || !path.fileSystemRepresentation)
			return (EINVAL);
		memset(un, 0, sizeof (*un));
		un->sun_family = AF_UNIX;
		un->sun_len = sizeof (*un);
		if (strlcpy(un->sun_path, path.fileSystemRepresentation,
		    sizeof (un->sun_path)) >= sizeof (un->sun_path))
			return (ENAMETOOLONG);
		const char *dir = path.stringByDeletingLastPathComponent.fileSystemRepresentation;
		struct stat st;
		if (lstat(dir, &st) != 0)
			return (errno);
		if (!S_ISDIR(st.st_mode) || st.st_uid != geteuid() ||
		    (st.st_mode & 077))
			return (EACCES);
		return (0);
	}
}

int
fsr_check_peer(int fd)
{
	uid_t uid;
	gid_t gid;
	int on = 1;
	struct timeval timeout = { .tv_sec = 30 };
	if (getpeereid(fd, &uid, &gid) != 0 || !uid || uid != geteuid())
		return (EPERM);
	if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof (on)) ||
	    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof (timeout)) ||
	    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof (timeout)))
		return (errno);
	return (0);
}

int
fsr_send(int fd, const void *buf, size_t len)
{
	while (len) {
		ssize_t n = send(fd, buf, len, 0);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return (n ? errno : EPIPE);
		len -= n;
		buf = (const char *)buf + n;
	}
	return (0);
}

int
fsr_recv(int fd, void *buf, size_t len)
{
	while (len) {
		ssize_t n = recv(fd, buf, len, 0);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return (n ? errno : ECONNRESET);
		len -= n;
		buf = (char *)buf + n;
	}
	return (0);
}
