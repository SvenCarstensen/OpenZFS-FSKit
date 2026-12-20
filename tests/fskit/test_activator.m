// SPDX-License-Identifier: CDDL-1.0

#import <FSKit/FSKit.h>
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include "fskit_client.h"

static struct statfs fixture_mount;
static int unmount_error;
static unsigned unmount_requests;
static int external_probe_error;
static unsigned external_probes;
static bool external_read_only;

static int
mock_getmntinfo(struct statfs **entries, int flags)
{
	assert(flags == MNT_NOWAIT);
	*entries = malloc(sizeof (**entries));
	assert(*entries != NULL);
	**entries = fixture_mount;
	return (1);
}

static int
mock_statfs(const char *path, struct statfs *entry)
{
	assert(strcmp(path, fixture_mount.f_mntonname) == 0);
	*entry = fixture_mount;
	return (0);
}

static int
mock_unmount(const char *path, int flags)
{
	assert(strcmp(path, fixture_mount.f_mntonname) == 0);
	assert(flags == (MNT_NOFOLLOW | MNT_NOBLOCK));
	unmount_requests++;
	errno = unmount_error;
	return (unmount_error == 0 ? 0 : -1);
}

static int
mock_probe_access(const char *pool, uint64_t *guid, bool *readOnly)
{
	assert(strcmp(pool, "Pool") == 0);
	external_probes++;
	*guid = 123;
	*readOnly = external_read_only;
	return (external_probe_error);
}

#define ZFS_FSKIT_ACTIVATOR_TESTING
#define getmntinfo_r_np(entries, flags) mock_getmntinfo(entries, flags)
#define statfs(path, entry) mock_statfs(path, entry)
#define unmount(path, flags) mock_unmount(path, flags)
#define zfs_fskit_remote_probe_access(pool, guid, ro) mock_probe_access(pool, guid, ro)
#include "ZFSFSKitActivator.m"
#undef zfs_fskit_remote_probe_access
#undef unmount
#undef statfs
#undef getmntinfo_r_np

@interface TestHost : ZFSHost
@property NSUInteger stopRequests;
@property NSUInteger selectionUpdates;
@end

@implementation TestHost
- (void)updateImageSelection
{
	self.selectionUpdates++;
}

- (void)stopHelperWithStatus:(NSString *)status
{
	self.stopRequests++;
	[super stopHelperWithStatus:status];
}
@end

static void wait_until(BOOL (^condition)(void));

static void
check_urls(void)
{
	assert([pool_in_url(resource_url(@"Test-Pool_1.2: A")) isEqualToString:@"Test-Pool_1.2: A"]);
	assert([pool_in_url([NSURL URLWithString:@"ZFS://LOCALHOST/Tank"]) isEqualToString:@"Tank"]);
	assert(resource_url(@"1pool") == nil);
	assert(resource_url(@"mirror") == nil);
	assert(resource_url([@"x" stringByPaddingToLength:240 withString:@"z" startingAtIndex:0]) == nil);
	for (NSString *invalid in @[@"zfs://localhost", @"https://localhost/Tank", @"zfs://example.org/Tank",
	    @"zfs://localhost.evil/Tank", @"zfs://localhost:23/Tank", @"zfs://localhost:/Tank",
	    @"zfs://user@localhost/Tank", @"zfs://localhost/Tank?rw", @"zfs://localhost/Tank#part",
	    @"zfs://localhost/Tank/Snapshot", @"zfs://localhost/Tank%2fother", @"zfs://localhost/Tank%00"]) {
		assert(pool_in_url([NSURL URLWithString:invalid]) == nil);
	}
	assert(mount_path([NSURL fileURLWithPath:@"/Volumes/Synthetic Pool"]) != nil);
	assert(mount_path([NSURL fileURLWithPath:@"/Volumes"]) == nil);
	assert(mount_path([NSURL fileURLWithPath:@"/Volumes/Pool/Child"]) == nil);
	assert(mount_path([NSURL fileURLWithPath:@"/System/Library"]) == nil);
	assert(mount_path([NSURL URLWithString:@"file://elsewhere/Volumes/Pool"]) == nil);
}

static void
check_image_batches(NSArray<NSURL *> *images, NSURL *root)
{
	TestHost *host = [[TestHost alloc] init];
	[host setValue:@YES forKey:@"supported"];
	BOOL (^idle)(void) = ^BOOL {
		return ([[host valueForKey:@"state"] unsignedIntegerValue] == HostIdle);
	};
	[host addImages:@[images[0]]];
	wait_until(idle);
	assert([[host valueForKey:@"images"] isEqualToArray:@[images[0]]]);
	assert(host.selectionUpdates == 1);

	[host addImages:@[images[0], images[1]]];
	wait_until(idle);
	assert([[host valueForKey:@"images"] isEqualToArray:@[images[0]]]);
	assert(host.selectionUpdates == 1);
	[host addImages:@[images[1], images[1]]];
	wait_until(idle);
	assert(host.selectionUpdates == 1);

	[host addImages:@[images[1], images[2]]];
	wait_until(idle);
	assert([[host valueForKey:@"images"] isEqualToArray:[images subarrayWithRange:NSMakeRange(0, 3)]]);
	assert(host.selectionUpdates == 2);
	[host addImages:@[images[3], [root URLByAppendingPathComponent:@"extra.img"]]];
	wait_until(idle);
	assert([[host valueForKey:@"images"] count] == 3 && host.selectionUpdates == 2);
	[host addImages:@[images[3]]];
	wait_until(idle);
	assert([[host valueForKey:@"images"] isEqualToArray:images]);
	assert(host.selectionUpdates == 3);

	[host setState:HostMounted status:@""];
	[host clearImages:nil];
	[host addImages:@[images[0]]];
	assert([[host valueForKey:@"images"] isEqualToArray:images]);
	assert(host.selectionUpdates == 3);
	[host setState:HostIdle status:@""];
	[host clearImages:nil];
	assert([[host valueForKey:@"images"] count] == 0 && host.selectionUpdates == 4);
	[host addImages:images];
	wait_until(idle);
	assert([[host valueForKey:@"images"] isEqualToArray:images]);
}

static void
check_images(const char *parent)
{
	NSString *base = [NSString stringWithUTF8String:parent];
	NSString *template = [base stringByAppendingPathComponent:@"activator.XXXXXX"];
	char *directory = strdup(template.fileSystemRepresentation);
	assert(directory != NULL && mkdtemp(directory) == directory);
	NSURL *root = [NSURL fileURLWithFileSystemRepresentation:directory isDirectory:YES relativeToURL:nil];
	NSMutableArray<NSURL *> *images = [NSMutableArray array];
	for (int i = 0; i < 4; i++) {
		NSURL *folder = [root URLByAppendingPathComponent:[NSString stringWithFormat:@"volume %d", i]
		    isDirectory:YES];
		assert(mkdir(folder.fileSystemRepresentation, 0700) == 0);
		NSURL *url = [folder URLByAppendingPathComponent:@"pool image.img"];
		int fd = open(url.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
		assert(fd >= 0 && close(fd) == 0);
		[images addObject:url];
	}
	check_image_batches(images, root);
	NSArray<NSString *> *paths = nil;
	assert(validate_images(images, YES, &paths) == nil && paths.count == 4);
	assert(validate_images(images, NO, &paths) == nil && paths.count == 4);
	assert(validate_images(@[images[0]], YES, &paths) != nil);
	assert(validate_images(@[images[0], images[0], images[2], images[3]], YES, &paths) != nil);
	assert(validate_images(@[root, images[1], images[2], images[3]], YES, &paths) != nil);
	assert(validate_images(@[[root URLByAppendingPathComponent:@"missing"],
	    images[1], images[2], images[3]], YES, &paths) != nil);
	assert(chmod(images[0].fileSystemRepresentation, 0644) == 0);
	assert(validate_images(images, YES, &paths) != nil);
	assert(chmod(images[0].fileSystemRepresentation, 0400) == 0);
	assert(validate_images(images, YES, &paths) == nil);
	assert(validate_images(images, NO, &paths) != nil);
	NSURL *linkURL = [root URLByAppendingPathComponent:@"alias.img"];
	assert(symlink(images[0].fileSystemRepresentation, linkURL.fileSystemRepresentation) == 0);
	assert(validate_images(@[linkURL, images[1], images[2], images[3]], YES, &paths) != nil);
	assert(unlink(linkURL.fileSystemRepresentation) == 0);
	assert(link(images[0].fileSystemRepresentation, linkURL.fileSystemRepresentation) == 0);
	assert(validate_images(@[linkURL, images[1], images[2], images[3]], YES, &paths) != nil);
	assert(unlink(linkURL.fileSystemRepresentation) == 0);
	for (NSURL *image in images) {
		assert(unlink(image.fileSystemRepresentation) == 0);
		assert(rmdir(image.URLByDeletingLastPathComponent.fileSystemRepresentation) == 0);
	}
	assert(rmdir(directory) == 0);
	free(directory);
}

static void
check_helper(void)
{
	NSArray *paths = @[@"/disk 1", @"/disk 2", @"/disk 3", @"/disk 4"];
	assert([helper_arguments(@"Pool", paths, YES) isEqualToArray:
	    (@[@"serve-ro", @"Pool", @"/disk 1", @"/disk 2", @"/disk 3", @"/disk 4"])]);
	assert([helper_arguments(@"Pool", paths, NO).firstObject isEqualToString:@"serve"]);
	assert(setenv("ZFS_FSKIT_SOCKET", "/test-overrides-must-not-be-inherited", 1) == 0);
	assert(helper_environment()[@"ZFS_FSKIT_SOCKET"] == nil);
	assert([helper_url(NSBundle.mainBundle).path hasSuffix:
	    @"Contents/Helpers/zfs-fskit-pool.app/Contents/MacOS/zfs-fskit-pool"]);
	assert([module_id(NSBundle.mainBundle) isEqualToString:defaultModuleID]);

	NSString *expected = @"Serving zfs://localhost/Pool";
	NSMutableData *partial = [NSMutableData data];
	NSString *last = nil;
	assert(!read_helper_output(partial, [@"warning\nServing zfs://" dataUsingEncoding:NSUTF8StringEncoding],
	    expected, &last));
	assert([last isEqualToString:@"warning"]);
	assert(!read_helper_output(partial, [@"localhost/Pool" dataUsingEncoding:NSUTF8StringEncoding],
	    expected, &last));
	assert(read_helper_output(partial, [@"\n" dataUsingEncoding:NSUTF8StringEncoding], expected, &last));
	assert([last isEqualToString:expected] && partial.length == 0);
	assert(!read_helper_output(partial, [@"Serving zfs://localhost/Other\n"
	    dataUsingEncoding:NSUTF8StringEncoding], expected, &last));
	NSString *tooLong = [@"x" stringByPaddingToLength:logLimit + 10 withString:@"x" startingAtIndex:0];
	assert(!read_helper_output(partial, [tooLong dataUsingEncoding:NSUTF8StringEncoding], expected, &last));
	assert(!read_helper_output(partial, [[expected stringByAppendingString:@"\n"]
	    dataUsingEncoding:NSUTF8StringEncoding], expected, &last));
	assert(partial.length == 0);
}

static void
wait_until(BOOL (^condition)(void))
{
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
	while (!condition() && [deadline timeIntervalSinceNow] > 0)
		[[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
	assert(condition());
}

static void
check_external_service(const char *parent)
{
	NSString *base = [NSString stringWithUTF8String:parent];
	NSString *template = [base stringByAppendingPathComponent:@"u.XXXXXX"];
	char *directory = strdup(template.fileSystemRepresentation);
	assert(directory != NULL && mkdtemp(directory) == directory);
	NSURL *root = [NSURL fileURLWithFileSystemRepresentation:directory isDirectory:YES relativeToURL:nil];
	NSURL *endpoint = [root URLByAppendingPathComponent:@"s"];
	const char *path = endpoint.fileSystemRepresentation;
	BOOL readOnly = NO;
	assert(external_service_error(endpoint, @"Pool", &readOnly) != nil && external_probes == 0);
	assert(symlink("missing", path) == 0);
	assert(verify_service_socket(endpoint) == EACCES);
	assert(unlink(path) == 0);

	/* Bind a relative name so long build paths cannot exceed sun_path. */
	struct sockaddr_un address = {.sun_family = AF_UNIX, .sun_len = sizeof (address), .sun_path = "s"};
	int cwd = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	int socketDirectory = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	assert(cwd >= 0 && socketDirectory >= 0);
	int fd = socket(AF_UNIX, SOCK_STREAM, 0);
	assert(fd >= 0);
	assert(fchdir(socketDirectory) == 0);
	mode_t previous = umask(077);
	assert(bind(fd, (struct sockaddr *)&address, sizeof (address)) == 0);
	(void)umask(previous);
	assert(fchdir(cwd) == 0);
	assert(close(socketDirectory) == 0 && close(cwd) == 0);
	assert(verify_service_socket(endpoint) == 0);
	assert(chmod(directory, 0755) == 0);
	assert(verify_service_socket(endpoint) == EACCES);
	assert(chmod(directory, 0700) == 0);
	assert(chmod(path, 0777) == 0);
	assert(verify_service_socket(endpoint) == EACCES);
	assert(chmod(path, 0700) == 0);

	external_probe_error = ENOENT;
	assert(external_service_error(endpoint, @"Pool", &readOnly) != nil && external_probes == 1);
	external_probe_error = EPROTO;
	assert(external_service_error(endpoint, @"Pool", &readOnly) != nil && external_probes == 2);
	external_probe_error = 0;
	assert(external_service_error(endpoint, @"Pool", &readOnly) == nil && !readOnly);
	readOnly = YES;
	assert(external_service_error(endpoint, @"Pool", &readOnly) == nil && readOnly);
	readOnly = NO;
	external_read_only = true;
	assert(external_service_error(endpoint, @"Pool", &readOnly) == nil && readOnly);

	assert(close(fd) == 0);
	assert(unlink(path) == 0);
	assert(rmdir(directory) == 0);
	free(directory);
}

static void
check_mount_lifecycle(void)
{
	strlcpy(fixture_mount.f_mntonname, "/Volumes/Synthetic Pool", sizeof (fixture_mount.f_mntonname));
	strlcpy(fixture_mount.f_mntfromname, "zfs://localhost/Pool", sizeof (fixture_mount.f_mntfromname));
	strlcpy(fixture_mount.f_fstypename, "zfs", sizeof (fixture_mount.f_fstypename));
	fixture_mount.f_fsid.val[0] = 123;
	assert(!is_pool_mount(&fixture_mount, @"Pool"));
	fixture_mount.f_flags_ext = MNT_EXT_FSKIT;
	assert(is_pool_mount(&fixture_mount, @"Pool") && !is_pool_mount(&fixture_mount, @"Other"));
	struct statfs device = fixture_mount;
	strlcpy(device.f_mntfromname, "/dev/disk1", sizeof (device.f_mntfromname));
	assert(!is_pool_mount(&device, @"Pool"));

	TestHost *host = [[TestHost alloc] init];
	[host setValue:@"Pool" forKey:@"pool"];
	[host setState:HostMounting status:@""];
	assert([host applicationShouldTerminate:(id)host] == NSTerminateCancel);
	assert(host.stopRequests == 0);
	[host mountCompleted:[NSURL fileURLWithPath:@"/Volumes/Synthetic Pool"] error:nil];
	assert([[host valueForKey:@"hasMountID"] boolValue]);
	assert(host.stopRequests == 0);
	unmount_error = EBUSY;
	[host unmount:nil];
	wait_until(^BOOL { return ([[host valueForKey:@"state"] unsignedIntegerValue] == HostMounted); });
	assert(unmount_requests == 1 && host.stopRequests == 0);
	unmount_error = 0;
	[host unmount:nil];
	wait_until(^BOOL { return (host.stopRequests == 1); });
	assert(unmount_requests == 2);

	[host setState:HostMounting status:@""];
	[host mountCompleted:[NSURL fileURLWithPath:@"/System/Library"] error:nil];
	assert(![[host valueForKey:@"hasMountID"] boolValue]);
	assert([host applicationShouldTerminate:(id)host] == NSTerminateCancel);
	assert(host.stopRequests == 1);
	[host setState:HostMounting status:@""];
	[host mountCompleted:nil error:[NSError errorWithDomain:NSPOSIXErrorDomain code:EPERM userInfo:nil]];
	assert(host.stopRequests == 2);

	/* Confirmed mounts, rejected mounts and external unmounts only change
	 * host state when the service belongs to somebody else. */
	[host setValue:@"Pool" forKey:@"pool"];
	[host setValue:@YES forKey:@"externalSession"];
	[host setState:HostMounting status:@""];
	[host mountCompleted:[NSURL fileURLWithPath:@"/Volumes/Synthetic Pool"] error:nil];
	assert([[host valueForKey:@"hasMountID"] boolValue]);
	assert([host applicationShouldTerminate:(id)host] == NSTerminateLater);
	wait_until(^BOOL { return ([[host valueForKey:@"state"] unsignedIntegerValue] == HostIdle); });
	assert(unmount_requests == 3 && host.stopRequests == 2);
	assert(![[host valueForKey:@"externalSession"] boolValue]);

	[host setValue:@"Pool" forKey:@"pool"];
	[host setValue:@YES forKey:@"externalSession"];
	[host setState:HostMounting status:@""];
	[host mountCompleted:[NSURL fileURLWithPath:@"/Volumes/Synthetic Pool"] error:nil];
	fixture_mount.f_fsid.val[0]++;
	[host refreshMount:nil];
	assert([[host valueForKey:@"state"] unsignedIntegerValue] == HostIdle);
	assert(unmount_requests == 3 && host.stopRequests == 2);

	[host setValue:@YES forKey:@"externalSession"];
	[host setState:HostMounting status:@""];
	[host mountCompleted:nil error:[NSError errorWithDomain:NSPOSIXErrorDomain code:EBUSY userInfo:nil]];
	assert(host.stopRequests == 2);
	assert(![[host valueForKey:@"externalSession"] boolValue]);
}

int
main(int argc, char **argv)
{
	@autoreleasepool {
		(void)mount_cli;
		(void)list_cli;
		assert(argc == 2);
		check_urls();
		check_images(argv[1]);
		check_helper();
		check_external_service(argv[1]);
		check_mount_lifecycle();
		puts("FSKit activator validation and mocked mount lifecycle passed");
		return (0);
	}
}
