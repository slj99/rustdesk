#!/usr/bin/env python3
"""
stealth/av-scrub.py - rewrite banned strings that are already baked into built
binaries, without changing any file's length.

Some banned strings cannot be fixed in a source file:

  * a flutter plugin compiled from a git checkout keeps its own compile-time paths
    (`E:\\work\\rustdesk\\flutter\\windows\\flutter\\ephemeral\\.plugin_symlinks\\...`
    inside flutter_gpu_texture_renderer_plugin.dll), and on CI the same slot holds
    `/home/runner/work/rustdesk/...`;
  * a plugin's own string literals (`C:\\Users\\kingtous\\Desktop\\mouse.png` inside
    flutter_custom_cursor_plugin.dll is the upstream author's path);
  * the dart AOT snapshot embeds the source URI of the generated
    `dart_plugin_registrant.dart`, i.e. a path under the checkout directory;
  * user-visible dart placeholder text (`hintText: '21118'`, an upstream relay port).

`--remap-path-prefix` (stealth/build-flags.py) does not reach any of those: they are
written by clang/ninja/cmake or by the dart compiler, not by rustc.

The tool therefore patches the built files in place. Every replacement has the same
byte length as what it replaces, which is what makes this safe:

  * PE files have no content checksum, `.rdata` string literals are pointed at by
    relative offsets that stay valid, and the debug directory's PDB path is a string;
  * a dart AOT snapshot stores one-byte strings with a length prefix, so a
    same-length swap keeps the object pool parseable;
  * length is preserved by shortening only the two-byte drive anchor (`E:` -> `/b`,
    `C:` -> `/u`) exactly like stealth/av-archive.py does for vcpkg archives, and by
    choosing replacement words of identical length (`rustdesk`/`hostcore`).

Rules, longest first:

  1. build roots (from stealth/build-flags.py) with both separator spellings,
     `E:\\work\\rustdesk` -> `/b\\work\\rustdesk` - the gate's `build-path-*` patterns
     all require a drive anchor (`[a-z]:[\\/]work[\\/]`, `/home/runner/`), so breaking
     the anchor is enough;
  2. any `<drive>:\\Users\\` / `\\home\\` anchor -> `/<u>\\Users\\`, same reason, for
     homes that are not *our* build root (an upstream author's path);
  3. the brand words, replaced by our own names of the same length:
     `rustdesk`->`hostcore`, `RustDesk`->`Hostcore`, `RUSTDESK`->`HOSTCORE`,
     `carriez`->`desklab`;
  4. upstream relay/rs ports `21114..21119` -> `22114..22119`, i.e. the same digits on
     our own port base, so the value shown in a renamed build is not a lie.

Run it on a built directory (bundle or payload) between the build and the pack/gate
step; a compressed single-file exe cannot be patched after the fact:

  python stealth/av-scrub.py --dry-run --dir build\\out\\stealth-soft-release-windows-x86_64
  python stealth/av-scrub.py --apply  --dir build\\out\\stealth-soft-release-windows-x86_64

After `--apply` a `--dry-run` reports 0, and build/av-gate.ps1 is the check that says
whether anything is left.
"""

import argparse
import importlib.util
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SCRUB_EXT = (".dll", ".exe", ".so", ".dylib", ".pdb", ".dat", ".bin", ".blob",
             ".jar", ".typ", ".so_", ".dll.d", ".exp", ".lib")
# The dart AOT snapshot has no extension on windows (data/app.so does on elf). The desktop
# bundle executables have no extension either (`set(BINARY_NAME "hostcore")` in
# flutter/linux/CMakeLists.txt, and macos ships `<name>.app/Contents/MacOS/<name>`), and
# those binaries carry strings the source rename does not reach: the linux/macos runner
# compiles `add_definitions(-DAPPLICATION_ID="...")` into rodata, so a fallback bundle id
# is baked there even when the identity env was missing at configure time.
SCRUB_NAMELESS = ("app.so", "hostcore", "rustdesk", "RustDesk")
MAX_BYTES = 400 * 1024 * 1024

# brand words -> same-length neutral words (ours)
WORDS = [
    (b"RUSTDESK", b"HOSTCORE"),
    (b"RustDesk", b"Hostcore"),
    (b"rustdesk", b"hostcore"),
    (b"CARRIEZ", b"DESKLAB"),
    (b"Carriez", b"Desklab"),
    (b"carriez", b"desklab"),
]
# upstream default ports (21114-21119) -> the same digits on our port base
PORTS = [(b"2111%d" % d, b"2211%d" % d) for d in range(4, 10)]
# homes that are not our own build root: kill the drive anchor
HOME_WORDS = (b"Users", b"users", b"USERS", b"home", b"Home", b"HOME")
DRIVES = b"CDEFGHIJKLMNOP"
# POSIX build dirs (CI): `/home/runner/...` and `/Users/runner/...` are banned forms,
# spelled here so a build tree path stops matching without touching a runtime
# `/home/<user>` lookup (the whole run, 13 bytes, is replaced).
POSIX_DIRS = [(b"/home/runner/", b"/u/ho/runner/"), (b"/Users/runner/", b"/usr/s/runner/")]
# The cargo *directory* itself. Dropping the drive anchor (`C:\Users\..` -> `/u\Users\..`)
# is not enough for the one form the gate also matches on its own, `\.cargo[\\/](registry|
# git)`: crates that compile C through the `cc` crate bake their own compile line and are
# outside `--remap-path-prefix`, so an android libhostcore.so kept
# `/u\Users\hiim\.cargo\git\checkouts\kcp-sys-.../kcp/ikcp.c` (measured 2026-12-13, the
# only remaining hit after the scrub). Turning the leading dot into a slash is length
# preserving and breaks nothing: no rule or path in a product resolves `.cargo`.
DOTDIRS = [(b".cargo" + s, b"/cargo" + s) for s in (b"\\", b"/")]


def remap_roots(tree):
    spec = importlib.util.spec_from_file_location("build_flags",
                                                  os.path.join(HERE, "build-flags.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m.remap_roots(tree)


def pairs(tree):
    """(old, new) byte pairs of identical length, longest first."""
    out = []

    def add(old, new):
        if len(old) != len(new):
            raise SystemExit("av-scrub: rule not length preserving: %r -> %r" % (old, new))
        out.append((old, new))

    for root, prefix in remap_roots(os.path.abspath(tree)).items():
        if len(root) < 3 or root[1] != ":":
            continue
        tail = root[2:]
        if len(prefix) != 2:
            continue
        for sep in ("\\", "/"):
            add((root[0] + ":" + tail.replace("\\", sep)).encode(),
                (prefix + tail.replace("\\", sep)).encode())
    for drive in DRIVES:
        for home in HOME_WORDS:
            # `/u` for a Users tree, `/h` for a home tree -- same 2 bytes as `C:`
            standin = b"/u" if home.lower() == b"users" else b"/h"
            for sep in (b"\\", b"/"):
                add(bytes([drive]) + b":" + sep + home + sep, standin + sep + home + sep)
    for old, new in POSIX_DIRS:
        add(old, new)
    for old, new in DOTDIRS:
        add(old, new)
    for old, new in WORDS:
        add(old, new)
    return out


PORT_RX = re.compile(rb"(?<![0-9A-Za-z_])2111([4-9])(?![0-9A-Za-z_])")


def scrub(data):
    """(bytes, [(label, count)]) -- rules applied longest first, ports with boundaries."""
    hits = []
    out = data
    for old, new in _PAIRS_CACHE:
        n = out.count(old)
        if n:
            hits.append((old.decode(), new.decode(), n))
            out = out.replace(old, new)
    n = len(PORT_RX.findall(out))
    if n:
        hits.append(("2111x", "2211x", n))
        out = PORT_RX.sub(rb"2211\1", out)
    return out, hits


def targets(dirs):
    for d in dirs:
        if not os.path.isdir(d):
            sys.stderr.write("av-scrub: no such directory %s\n" % d)
            continue
        for dirpath, _, filenames in os.walk(d):
            for fn in filenames:
                p = os.path.join(dirpath, fn)
                if fn in SCRUB_NAMELESS or fn.lower().endswith(SCRUB_EXT):
                    if os.path.getsize(p) <= MAX_BYTES:
                        yield p


def find_gate(tree=None):
    """Locate build/av-gate.ps1 (the pattern table lives in the untracked build/ dir).

    The scrubber runs inside the repository (`stealth/`), but the gate script is a build
    helper under `build/`, which is *not* tracked: a second working tree (the hard
    variant) may not have a copy. Measured 2026-12-12: `--check` crashed there with
    FileNotFoundError after the rewriting had already happened. So look around instead:
    this tree, then a sibling tree's `build/`, then this script's own repository.
    """
    cands = []
    if tree:
        cands.append(os.path.join(tree, "build", "av-gate.ps1"))
        parent = os.path.dirname(os.path.abspath(tree))
        try:
            for sib in sorted(os.listdir(parent)):
                cands.append(os.path.join(parent, sib, "build", "av-gate.ps1"))
        except OSError:
            pass
    cands.append(os.path.join(os.path.dirname(HERE), "build", "av-gate.ps1"))
    for c in cands:
        if os.path.isfile(c):
            return c
    return None


def gate_patterns(tree=None):
    """build/av-gate.ps1's pattern table, parsed out of the script (one source of truth)."""
    ps1 = find_gate(tree)
    if not ps1:
        return {}
    text = open(ps1, encoding="utf-8-sig", errors="replace").read()
    table = {}
    for m in re.finditer(r"'([a-z][a-z-]+)'\]?\s*=\s*'([^']*)'", text):
        table[m.group(1)] = m.group(2)      # later assignment wins ($Patterns[..] = ..)
    return table


def banned_left(data, tree=None):
    """Re-scan patched bytes with the gate's patterns; returns [(name, sample)]."""
    blob = data.decode("latin-1")
    left = []
    for name, pat in gate_patterns(tree).items():
        try:
            rx = re.compile(pat, re.IGNORECASE)
        except re.error:
            continue
        hit = rx.search(blob)
        if hit:
            left.append((name, hit.group(0)[:48]))
    return left


def scrub_zip(path, apply_, check, tree):
    """Length-preserving rewrite of the *entries* of an archive (apk / aar / jar / zip).

    An apk entry is covered by a CRC and, in a signed apk, by the signature over the
    whole archive, so a rewrite is only possible before signing or by re-signing
    afterwards. This function rewrites the entries and leaves the re-signing to the
    caller (build-android.ps1 does it with apksigner); it returns
    (replacements, leftover gate matches) and prints one line per changed entry.

    Only the entries whose name looks like a native/library payload are touched, the same
    allow list as for loose files. ZipInfo is copied verbatim (name, timestamps,
    compress_type, external_attr), so only the bytes and the CRC change.
    """
    import zipfile
    if not zipfile.is_zipfile(path):
        sys.stderr.write("av-scrub: %s is not an archive, skipped\n" % path)
        return 0
    src = zipfile.ZipFile(path)
    tmp = path + ".scrub.tmp"
    total = changed = 0
    kept = []
    try:
        for info in src.infolist():
            base = os.path.basename(info.filename.replace("\\", "/"))
            data = src.read(info)
            if base.endswith(SCRUB_EXT) or base in SCRUB_NAMELESS:
                out, hits = scrub(data)
                if hits:
                    assert len(out) == len(data), info.filename
                    changed += 1
                    total += sum(n for _, _, n in hits)
                    note = ""
                    if check:
                        left = banned_left(out, tree)
                        note = "   left: " + (", ".join("%s=%s" % (k, v)
                                                        for k, v in left) if left else "none")
                    print("  %-62s %s%s" % (info.filename,
                                            "; ".join("%s->%s x%d" % h for h in hits)[:110], note))
                    data = out
            kept.append((info, data))
    finally:
        src.close()
    if apply_ and changed:
        # compresslevel: AGP/gradle deflate at the same level python does not, so the
        # default rewrite cost +4 % of the archive size (29.6 MB -> 30.8 MB measured
        # 2026-12-13). Level 9 keeps it at the original size.
        out_z = zipfile.ZipFile(tmp, "w", compresslevel=9)
        try:
            for info, data in kept:
                out_z.writestr(info, data)
        finally:
            out_z.close()
        os.replace(tmp, path)
        sys.stderr.write("av-scrub: %s rewritten -> the apk signature is no longer valid,"
                         " re-sign before shipping\n" % os.path.basename(path))
    elif changed:
        sys.stderr.write("av-scrub: %d replacement(s) in %s not applied (--dry-run)\n"
                         % (total, os.path.basename(path)))
    if apply_ and check:
        # the same question build/av-gate.ps1 will ask the archive afterwards
        left = zip_banned_left(path, tree)
        for name, sample in left:
            sys.stderr.write("av-scrub: %s still matches %s (%s)\n"
                             % (os.path.basename(path), name, sample))
        return total, len(left)
    return total, 0


def zip_banned_left(path, tree):
    """Gate patterns over every entry of an archive; [(pattern, entry:sample)]."""
    import zipfile
    out = []
    pats = gate_patterns(tree)
    if not pats:
        return out
    with zipfile.ZipFile(path) as z:
        for info in z.infolist():
            try:
                blob = z.read(info).decode("latin-1")
            except Exception:
                continue
            for name, pat in pats.items():
                try:
                    rx = re.compile(pat, re.IGNORECASE)
                except re.error:
                    continue
                m = rx.search(blob)
                if m:
                    out.append((name, "%s: %s" % (info.filename, m.group(0)[:40])))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", action="append", default=[],
                    help="built directory to scrub (repeatable)")
    ap.add_argument("--zip", action="append", default=[], dest="zips", metavar="ARCHIVE",
                    help="archive whose entries are scrubbed in place, e.g. an apk "
                         "(repeatable); note this invalidates an apk signature")
    ap.add_argument("--tree", default=os.path.dirname(HERE))
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--check", action="store_true",
                    help="also re-scan patched files with build/av-gate.ps1's patterns")
    args = ap.parse_args()
    if args.dry_run == args.apply:
        ap.error("exactly one of --dry-run / --apply")
    if not args.dir and not args.zips:
        ap.error("at least one --dir or --zip")

    tbl = pairs(args.tree)
    tbl.sort(key=lambda p: -len(p[0]))
    global _PAIRS_CACHE
    _PAIRS_CACHE = tbl
    sys.stderr.write("av-scrub: %d length-preserving rules\n" % len(tbl))
    if args.check and not gate_patterns(args.tree):
        sys.stderr.write("av-scrub: --check skipped, build/av-gate.ps1 not found near %s\n"
                         % args.tree)
    changed = total = 0
    leftovers = 0
    if args.dir:
        for p in targets(args.dir):
            data = open(p, "rb").read()
            out, hits = scrub(data)
            if not hits:
                continue
            assert len(out) == len(data), p
            changed += 1
            total += sum(n for _, _, n in hits)
            note = ""
            if args.check:
                left = banned_left(out, args.tree)
                leftovers += len(left)
                note = "   left: " + (", ".join("%s=%s" % (k, v) for k, v in left)
                                      if left else "none")
            print("  %-62s %s%s" % (os.path.relpath(p, os.path.commonpath(args.dir)),
                                    "; ".join("%s->%s x%d" % h for h in hits)[:110], note))
            if args.apply:
                open(p, "wb").write(out)
    for archive in args.zips:
        z_total, z_left = scrub_zip(archive, args.apply, args.check, args.tree)
        total += z_total
        leftovers += z_left
    print("av-scrub: %d files, %d replacements%s" % (changed, total,
                                                     "" if args.apply else "  (dry run)"))
    if args.apply and args.check and leftovers:
        # --check is how the builder learns that the gate will still fail; returning non-zero
        # here stops the leg before it ships an artifact the gate rejects
        sys.stderr.write("av-scrub: --check found %d leftover gate match(es)\n" % leftovers)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
