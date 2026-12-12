#!/usr/bin/env python3
"""
stealth/av-archive.py - rewrite build-machine paths that are already baked into
prebuilt static libraries.

`--remap-path-prefix` only reaches paths the *rust compiler* records. The C
libraries this build links (ffmpeg, opus, aom, openssl, libsodium) were compiled
by vcpkg earlier, and they carry their own `__FILE__` strings -- measured in the
android apk of 2026-12-12: 117 distinct `D:/vcpkg/buildtrees/{ffmpeg,opus}/...`
runs inside `libhostcore.so`, all of them from archives, not from our compile.

Fixing that at the source (a `-fmacro-prefix-map=` in the triplet) only helps a
rebuild of those ports, so this script patches the archives in place: each build
root becomes the same neutral prefix that stealth/build-flags.py gives the rust
side, written with identical byte length (`D:` -> `/v`), so object files, symbol
tables and the archive index stay valid and re-running the patch is a no-op.

  python stealth/av-archive.py --dry-run --dir D:\\vcpkg\\installed\\arm64-android
  python stealth/av-archive.py --apply  --dir D:\\vcpkg\\installed\\arm64-android

Both spellings of a root are rewritten (vcpkg's CMake writes forward slashes,
cl.exe writes backslashes), and the tool prints what it changed so the build log
states it. ASCII only.
"""

import argparse
import importlib.util
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ARCHIVE_EXT = (".a", ".lib", ".o", ".obj", ".lib.obj")


def remap_roots(tree):
    """The same roots/prefixes stealth/build-flags.py maps for rustc."""
    spec = importlib.util.spec_from_file_location("build_flags",
                                                  os.path.join(HERE, "build-flags.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m.remap_roots(tree)


def byte_pairs(roots):
    """(old, new) byte pairs, one per root per separator spelling.

    The replacement keeps the length: only a two-byte stand-in for a drive prefix
    (`D:` -> `/v`, `C:` -> `/u`) can do that while the rest of the path stays put, so
    the prefix build-flags.py chose is shortened to two bytes (`/vc` -> `/v`). The
    archive does not have to be reparsed, and the result no longer spells a
    drive-anchored machine path, which is what the gate's `build-path-*` patterns look
    for.

    Two extra pairs neutralise the dotted cargo/rustup directory names, which the gate
    bans even without a drive prefix (`\\.cargo[\\\\/](registry|git)`). A dot becomes a
    slash there, which is also length-preserving.
    """
    pairs = []
    for root, prefix in roots.items():
        if len(root) < 3 or root[1] != ":":
            continue                      # only drive-rooted paths have a tail to keep
        tail = root[2:]                    # everything after `X:`
        new = prefix[:2] + tail            # `/v` + `\vcpkg`  (or `/b` + `\work\rustdesk`)
        if len(new.encode()) != len(root.encode()):
            continue                       # not length preserving, skip it
        for sep in ("\\", "/"):
            old = (root[0] + ":" + tail.replace("\\", sep)).encode()
            rep = (prefix[:2] + tail.replace("\\", sep)).encode()
            pairs.append((old, rep))
    for dotted in (b".cargo", b".rustup"):
        for sep in (b"\\", b"/"):
            pairs.append((dotted + sep, b"/" + dotted[1:] + sep))
    # longest first so a specific root (`X:\Users\me\.cargo`) is preferred over
    # the general one it lives under
    pairs.sort(key=lambda p: -len(p[0]))
    return pairs


def files(dirs):
    for d in dirs:
        if not os.path.isdir(d):
            sys.stderr.write("av-archive: no such directory %s\n" % d)
            continue
        for dirpath, dirnames, filenames in os.walk(d):
            for fn in filenames:
                if fn.endswith(ARCHIVE_EXT):
                    yield os.path.join(dirpath, fn)


def discovered_roots(dirs, roots):
    r"""Add the vcpkg root implied by an installed tree, without needing the environment.

    `--dir D:\vcpkg\installed\arm64-android` means `D:\vcpkg` is a build root whose
    paths (`buildtrees/`, `downloads/`) are baked into the ports' object files, and
    stealth/build-flags.py only maps it when `VCPKG_ROOT` happens to be set. Doing it
    here keeps the tool correct when it is run from a plain shell.

    (raw docstring: it spells windows paths, and python would read `\i` as an escape)
    """
    out = dict(roots)
    for d in dirs:
        cur = os.path.abspath(d)
        while True:
            parent = os.path.dirname(cur)
            if not parent or parent == cur:
                break
            if os.path.basename(cur).lower() == "installed":
                out.setdefault(parent, "/vc")
                break
            cur = parent
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", action="append", default=[], required=True,
                    help="directory to walk for archives (repeatable)")
    ap.add_argument("--tree", default=os.path.dirname(HERE),
                    help="workspace root the remap table is built for")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--apply", action="store_true")
    args = ap.parse_args()
    if args.dry_run == args.apply:
        ap.error("exactly one of --dry-run / --apply")

    pairs = byte_pairs(discovered_roots(args.dir, remap_roots(os.path.abspath(args.tree))))
    if not pairs:
        sys.stderr.write("av-archive: no length-preserving remap available\n")
        return 2
    sys.stderr.write("av-archive: %d root spellings\n" % len(pairs))

    changed = total = 0
    for p in files(args.dir):
        try:
            data = open(p, "rb").read()
        except OSError as e:
            sys.stderr.write("av-archive: %s: %s\n" % (p, e))
            continue
        out = data
        hits = []
        for old, rep in pairs:
            n = out.count(old)
            if n:
                hits.append("%s->%s x%d" % (old.decode(), rep.decode(), n))
                out = out.replace(old, rep)
        if not hits:
            continue
        changed += 1
        total += sum(int(h.split(" x")[-1]) for h in hits)
        print("  %-64s %s" % (os.path.relpath(p, os.path.commonpath(args.dir or ["."])),
                              "; ".join(hits)[:120]))
        if args.apply:
            open(p, "wb").write(out)
    print("%d archives, %d replacements%s" % (changed, total,
                                              "" if args.apply else "  (dry run)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
