#!/usr/bin/env python3
# SPDX-License-Identifier: CDDL-1.0
"""Operate the existing FSKit pool selected by the private build/pool.json."""

import argparse
from contextlib import ExitStack
from ctypes import CDLL, c_int, c_void_p, get_errno
import errno
import json
import os
from pathlib import Path
import re
import stat
import sys


POOL_COMMANDS = ("status", "scrub", "serve-ro", "serve")
SOCKET_COMMANDS = ("serve-ro", "serve")
SOCKET_ENV = "ZFS_FSKIT_SOCKET"
SOCKET_PATH_MAX = 103
POOL_NAME = re.compile(r"[A-Za-z][A-Za-z0-9_.-]{0,62}")
ACL_TYPE_EXTENDED = 0x100


class LocalError(Exception):
    pass


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    commands = result.add_subparsers(dest="operation", required=True)
    for operation in (*POOL_COMMANDS, "ls"):
        commands.add_parser(operation)
    put = commands.add_parser("put")
    put.add_argument("source", metavar="SOURCE")
    put.add_argument("name", metavar="NAME")
    get = commands.add_parser("get")
    get.add_argument("name", metavar="NAME")
    get.add_argument("destination", metavar="DEST")
    return result


def check_private(fd, uid, mode, check_type, label):
    details = os.fstat(fd)
    if not (check_type(details.st_mode) and details.st_uid == uid and
            stat.S_IMODE(details.st_mode) == mode):
        raise LocalError(f"{label} must have the expected file type, owner and mode {mode:04o}")
    if sys.platform == "darwin":
        # macOS ACLs can grant access despite the file mode.
        library = CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        library.acl_get_fd_np.argtypes = [c_int, c_int]
        library.acl_get_fd_np.restype = c_void_p
        library.acl_free.argtypes = [c_void_p]
        acl = library.acl_get_fd_np(fd, ACL_TYPE_EXTENDED)
        if acl:
            library.acl_free(acl)
            raise LocalError(f"{label} must have no extended ACL")
        failure = get_errno()
        if failure != errno.ENOENT:
            raise OSError(failure, os.strerror(failure), label)


def unique_keys(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate key")
    return result


def read_pool(config):
    try:
        data = json.load(config, object_pairs_hook=unique_keys)
    except (ValueError, RecursionError):
        raise LocalError("build/pool.json must contain valid JSON with unique keys") from None
    if not isinstance(data, dict) or set(data) != {"pool", "members"}:
        raise LocalError("build/pool.json must contain exactly pool and members")
    pool, members = data["pool"], data["members"]
    if not isinstance(pool, str) or not POOL_NAME.fullmatch(pool):
        raise LocalError("build/pool.json must contain a valid pool name")
    if (not isinstance(members, list) or len(members) != 4 or
            any(not isinstance(member, str) or not member or member.startswith("-") or
                "\0" in member for member in members)):
        raise LocalError("build/pool.json must contain four member references in slot order")
    return pool, members


def check_socket(directory_fd, uid, path, serving):
    if len(os.fsencode(path)) > SOCKET_PATH_MAX:
        raise LocalError(f"The local socket path must be at most {SOCKET_PATH_MAX} bytes")
    try:
        details = os.stat(path.name, follow_symlinks=False, dir_fd=directory_fd)
    except FileNotFoundError:
        if serving:
            return
        raise LocalError("No local service socket in build/s. Start serve-ro or serve first.") from None
    if serving:
        raise LocalError("The local socket path build/s already exists")
    if not stat.S_ISSOCK(details.st_mode) or details.st_uid != uid:
        raise LocalError("build/s must be a socket owned by the current user")


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        uid = os.geteuid()
        if not uid or uid != os.getuid():
            raise LocalError("Run as an ordinary user")
        if SOCKET_ENV in os.environ:
            raise LocalError(f"Unset {SOCKET_ENV} before running this command")

        repo = Path(__file__).resolve().parents[1]
        build = repo / "build"
        socket_path = build / "s"
        os.umask(0o077)
        with ExitStack() as stack:
            directory_fd = os.open(build, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            stack.callback(os.close, directory_fd)
            check_private(directory_fd, uid, 0o700, stat.S_ISDIR, "build")
            config_fd = os.open("pool.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                dir_fd=directory_fd)
            stack.callback(os.close, config_fd)
            check_private(config_fd, uid, 0o600, stat.S_ISREG, "build/pool.json")
            config = stack.enter_context(os.fdopen(config_fd, encoding="utf-8", closefd=False))
            pool, members = read_pool(config)

            operation = args.operation
            serving = operation in SOCKET_COMMANDS
            if serving or operation not in POOL_COMMANDS:
                check_socket(directory_fd, uid, socket_path, serving)
        environment = os.environ.copy()
        if operation in POOL_COMMANDS:
            executable = repo / "scripts/fskit-ssds.py"
            command = [str(executable), operation, pool, *members]
            if serving:
                command.extend(("--socket", str(socket_path)))
        else:
            executable = repo / "zfs-fskit-files"
            command = [str(executable), operation, pool]
            if operation == "put":
                command.extend((args.source, args.name))
            if operation == "get":
                command.extend((args.name, args.destination))
            environment[SOCKET_ENV] = str(socket_path)
        os.execve(executable, command, environment)
    except (LocalError, OSError, UnicodeError) as error:
        print(f"fskit-local: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
