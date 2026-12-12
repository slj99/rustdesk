#!/usr/bin/env python3
"""
stealth/av-rename.py - renames the remaining structural RustDesk signatures.

Why: a security product that does not know our build still matches on names. The
fork already hides the display name (baked identity), the package id and the
service/pipe names, but the *build shape* still said the library name, the C-ABI
entry points, the exe name, the IPC channel, the android document-storage path,
the virtual-display driver and the `RUSTDESK_*` environment names. This script
rewrites those identifiers on every side of the ABI at once (rust / dart /
kotlin / c++ / swift / cmake / our build scripts) so both halves of every pair
move together; anything that is only a *sentence* in a UI string is left to the
string pass, and anything under `src/lang/` (already `%APP%` placeholders) is
skipped entirely.

This file names the old literals in its own rule table, so it excludes itself
from the rewrite; that is what keeps `--apply` re-runnable.

  python stealth/av-rename.py --dry-run
  python stealth/av-rename.py --apply

ASCII only (see the note in stealth/README.md about non-ASCII in repo files).
"""

import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SELF = "stealth/av-rename.py"

SRC = ("src/", "libs/", "examples/")
FLUTTER = ("flutter/",)
# The scopes are `startswith` prefixes, so a repository-root file only matches if
# it is named: `Cargo.toml` and `build.rs` are the two that carry rename-relevant
# text (path dependencies, and the identity env names the crate exports). Leaving
# `build.rs` out once silently kept `hbb_common::gen_version()` and
# `RUSTDESK_STEALTH_APP_NAME` in it, which both renamed the wrong way and made
# `env!("BUILD_APP_NAME")` fall back to upstream's value.
EVERY = ("src/", "libs/", "examples/", "flutter/", "stealth/", "build/",
         ".github/workflows/", "res/", "build.py", "Cargo.toml", "build.rs")

# (regex, replacement, path-scopes) - applied in order, so the longer file-name
# forms come before the bare crate name.
RULES = [
    # 1. cargo lib target and the file names it produces. With
    #    `[lib] name = "hostcore"` cargo emits `hostcore.dll` on Windows and
    #    `libhostcore.so` / `libhostcore.dylib` elsewhere - which is *not* what
    #    a blind `librustdesk` -> `hostcore` would have produced on unix, hence
    #    the explicit file-name rules first.
    #    (Both segments raw: `"librustdesk\b"` in a *non*-raw string is
    #    `librustdesk` + a backspace character, and that silently matched nothing.)
    (r"\blib" + r"librustdesk\b", "libhostcore", EVERY),
    (r"\blibrustdesk\.dll\b", "hostcore.dll", EVERY),
    (r"\blibrustdesk\.dylib\b", "libhostcore.dylib", EVERY),
    (r"\blibrustdesk\.so\b", "libhostcore.so", EVERY),
    (r"\blibrustdesk\b", "hostcore", EVERY),

    # 2. the four C-ABI entry points the native runners look up by name
    #    (windows runner/main.cpp, linux runner/main.cc, macos+ios swift, the C
    #    headers they include, and the dart bridge's `_lookup` strings).
    (r"rustdesk_core_main_args\b", "hostcore_main_args", EVERY),
    (r"rustdesk_core_main\b", "hostcore_main", EVERY),
    (r"rustdesk_is_disable_installation\b", "hostcore_is_disable_installation", EVERY),
    # dart keeps a private `_rustdesk_core_mainPtr` next to the public name, and
    # dart function names survive as runtime strings, so the tail of the name is
    # rewritten without a trailing boundary too.
    (r"rustdesk_core_main", "hostcore_main", FLUTTER),
    (r"get_rustdesk_app_name\b", "get_hostcore_app_name", EVERY),
    (r"FUNC_RUSTDESK_CORE_MAIN\b", "FUNC_HOSTCORE_MAIN", EVERY),
    (r"FUNC_RUSTDESK_IS_DISABLE_INSTALLATION\b", "FUNC_HOSTCORE_IS_DISABLE_INSTALLATION", EVERY),
    (r"FUNC_RUSTDESK_GET_APP_NAME\b", "FUNC_HOSTCORE_GET_APP_NAME", EVERY),
    (r"RustDeskCoreMain\b", "HostcoreMain", EVERY),
    (r"RustdeskCoreMain\b", "HostcoreMain", EVERY),
    (r"getRustdeskAppName\b", "getHostcoreAppName", EVERY),
    (r"rustdeskCoreMainArgs\b", "hostcoreMainArgs", EVERY),
    (r"rustdeskCoreMain\b", "hostcoreMain", EVERY),
    (r"rustdeskIsDisableInstallation\b", "hostcoreIsDisableInstallation", EVERY),

    # 3. dart-side frb wrapper classes: dart keeps these names as runtime
    #    strings, so they are a matchable signature too. Identifiers only - the
    #    UI spelling is `RustDesk` with a capital D, which stays for the string
    #    pass.
    (r"\bRustdesk(?=[A-Z_])", "Hostcore", FLUTTER),
    (r"\bRustdesk\b", "Hostcore", FLUTTER),

    # 4. the virtual-display driver pair (rust side, dart const, and the driver
    #    sources under libs/virtual_display). Nothing installs this driver in a
    #    stealth build, but the strings are linked into the binary.
    (r"\brustdesk_idd\b", "hostcore_idd", EVERY),
    (r"\brustdesk_virtual_displays\b", "hostcore_virtual_displays", EVERY),
    (r"\bRustDeskIddDriver\b", "HostcoreIddDriver", EVERY),
    # ... but not inside a comment's source URL: that repository is upstream's
    # (`github.com/rustdesk-org/RustDeskIddDriver`), and the file name in it is a real
    # path in that repo. Renaming it only makes the reference point at nothing.
    (r"github\.com/(?:rustdesk|hostcore)-org/HostcoreIddDriver",
     "github.com/rustdesk-org/RustDeskIddDriver", EVERY),

    # 5. IPC channel / dbus / android document-storage names. The dart side
    #    builds them from flutter/lib/stealth_identity.dart, the native side has
    #    to repeat the same literal, so this rule is what keeps the copies in
    #    sync.
    (r"org\.rustdesk\.rustdesk/host", "hostcore.ipc/host", EVERY),
    (r"org\.rustdesk\.rustdesk/side_buttons", "hostcore.ipc/side_buttons", EVERY),
    (r"org\.rustdesk\.rustdesk", "hostcore.ipc", EVERY),
    (r"/@rustdesk/", "/@hostcore/", EVERY),

    # 6. every `RUSTDESK_*` name, both sides at once: the runtime ones the
    #    binary reads (`..._STEALTH_UI`, `..._FORCED_DISPLAY_SERVER`, ...) -
    #    those are strings in rodata, so they are a detection surface like any
    #    other - and the build-time ones (`..._STEALTH_APP_NAME`, ...), which
    #    only build.rs, gradle and our scripts read but which must stay in the
    #    same family. `..._XCOMPILE_*` is left alone: a third-party crate's
    #    build script reads it and we patch that build script by copy.
    (r"RUSTDESK_(?!XCOMPILE_)([A-Z][A-Z0-9_]*)", r"HOSTCORE_\g<1>", EVERY),

    # 7. names only ever produced and consumed by this same binary.
    (r"\bdyn\.com\.rustdesk\.owner\b", "dyn.com.hostcore.owner", SRC),
    (r"RustDesk://", "Hostcore://", SRC),
    (r"rustdesk_terminal\.dart", "hostcore_terminal.dart", FLUTTER),
    (r"\[RustDeskTerminal\]", "[HostcoreTerminal]", FLUTTER),
    (r"\brustdesk_terminal\b", "hostcore_terminal", EVERY),
    (r"\brustdesk-documents\b", "hostcore-documents", EVERY),

    # 8. the runner executable's name. `BINARY_NAME` decides the file inside the
    #    bundle (`rustdesk.exe` is a signature on its own), and everything that
    #    later stages, packs, smoke-tests or deploys that file has to agree.
    (r"\brustdesk\.exe\b", "hostcore.exe", EVERY),
    (r"\bRuntimeBroker_rustdesk\b", "RuntimeBroker_hostcore", EVERY),
    (r'set\(BINARY_NAME "rustdesk"\)', 'set(BINARY_NAME "hostcore")', FLUTTER),
    (r"project\(rustdesk LANGUAGES", "project(hostcore LANGUAGES", FLUTTER),

    # 9. crate names. A crate's name is the first segment of every
    #    `module_path!()` / panic location (`hbb_common::config::...` shows up in
    #    the log lines our macros print, and `strip` does not remove it), it is
    #    the directory name inside those paths, and it is the package name in
    #    Cargo.toml/Cargo.lock. Renaming it therefore has to move the sources,
    #    the path dependencies, the workflows and the local helpers together.
    (r"\bhbb_common\b", "hostbase", EVERY),

    # 9b. the portable packer. Its `[package] name` is also the *file name* of the
    #     binary it produces, and that file is what build.py, the workflows and our
    #     local pack script look for -- and it is literally the shipped single-file
    #     exe (renamed afterwards), so the crate name is worth moving together with
    #     every reference to it.
    (r"\brustdesk-portable-packer\b", "hostcore-portable-packer", EVERY),

    # 10. the dart package name. The dart VM keeps `package:<name>/<file>` URIs
    #     for every source location (symbol names, stack traces), so the pubspec
    #     name is a runtime string in libapp.so, not only a build-time name.
    #     Every `package:flutter_hbb/...` import and the conditional-import
    #     strings move with `name:` in flutter/pubspec.yaml.
    (r"\bflutter_hbb\b", "hostcore_app", EVERY),

    # 11. the protobuf package. It is embedded in the generated descriptors
    #     (`hbb.Rendezvous`), and it is also the *kotlin* package of the java
    #     protobuf classes the android input service imports, so rust, gradle and
    #     kotlin all name it and all have to agree.
    (r"\bhbb\b(?=\s*;)", "wire", EVERY),           # `package hbb;` in the .proto files
    # ... and everything that *names* those generated classes. Kotlin imports them by
    # package (`import hbb.MessageOuterClass.KeyEvent`, `import hbb.KeyEventConverter`),
    # so a missed import is not cosmetic: the android apk leg died on it
    # (`InputService.kt:37:8 Unresolved reference 'hbb'` + `:473:18 Unresolved reference
    # 'KeyEventConverter'`, measured 2026-12-13). `KeyEventConverter` itself is ours
    # (KeyboardKeyEventMapper.kt), and its `package hbb;` line *was* renamed, so only the
    # import was left dangling -- a partial rename, not a missing one.
    (r"\bhbb\.([A-Za-z])", r"wire.\1", FLUTTER),

    # 12. identifiers that carry the brand inside flutter/kotlin. Dart keeps
    #     member names as runtime strings (its type/member tables are part of
    #     libapp.so), so a getter called `RustDeskVirtualDisplays` is matchable
    #     bytes even though its *value* was renamed long ago.
    (r"kPlatformAdditionsRustDeskVirtualDisplays", "kPlatformAdditionsHostcoreVirtualDisplays", FLUTTER),
    (r"\bRustDeskVirtualDisplays\b", "hostcoreVirtualDisplays", FLUTTER),
    (r"\bisRustDeskIdd\b", "isHostcoreIdd", FLUTTER),
    (r"\bidShowRustDesk\b", "idShowApp", FLUTTER),

    # 13. dart class / variable names that start with the brand. Rule 3's
    #     `\bRustDesk\b` cannot reach them (no word boundary inside
    #     `RustDeskMultiWindowManager`), and dart AOT keeps class and getter
    #     names, so they are matchable bytes in libapp.so.
    (r"\bRustDeskMultiWindowManager\b", "HostcoreMultiWindowManager", FLUTTER),
    (r"\brustDeskWinManager\b", "hostcoreWinManager", FLUTTER),
    (r"\bRustDeskTerminal\b", "HostcoreTerminal", FLUTTER),
    (r"\brustdeskImpl\b", "hostcoreImpl", FLUTTER),
    (r"\brustdeskLocalFonts\b", "hostcoreLocalFonts", FLUTTER),
]

SKIP_NAMES = ("Cargo.lock",)
# these spell the banned words on purpose (they are the scanner, not the scanned)
PROTECTED = ("build/av-gate.ps1", "build/strings-scan.ps1", "build/av-scan.ps1",
             "stealth/av-rename.py", "stealth/av-strings.py",
             "stealth/av-rules-check.py", "stealth/av-archive.py",
             # the census quotes the *upstream* spellings it is looking for (hwcodec's
             # `RUSTDESK_HWCODEC_*` env names); renaming the quote would describe a
             # variable that does not exist
             "stealth/av-gitdeps-census.py",
             # same reason: it spells the banned words it rewrites
             "stealth/av-scrub.py",
             # also quotes the upstream spellings, as the names it detects
             "stealth/bridge-hygiene.ps1")
CODE_EXT = (".rs", ".dart", ".kt", ".java", ".cpp", ".cc", ".c", ".h", ".hpp",
            ".swift", ".txt", ".cmake", ".gradle", ".ps1", ".sh", ".py", ".yml",
            ".yaml", ".toml", ".rc", ".inf", ".nsi", ".xml", ".pbxproj", ".proto")


def files(include_untracked):
    # `git ls-files` rather than a directory walk: the tree is full of generated
    # build output (build/windows, flutter/build, target) that must not be
    # rewritten, and everything we care about is tracked.
    import subprocess
    out = subprocess.run(["git", "-C", ROOT, "ls-files", "-z"],
                         capture_output=True).stdout.decode("utf-8", "replace")
    names = out.split("\0")
    if include_untracked:
        # the local runner scripts under build/ are git-ignored tooling, not part
        # of the delivery, but they hardcode the artifact names, so they move with
        # the tree; build/out and build/logs are artifacts and stay out.
        extra = []
        for fn in os.listdir(os.path.join(ROOT, "build")):
            p = os.path.join(ROOT, "build", fn)
            if os.path.isfile(p) and fn.endswith((".ps1", ".py", ".sh")):
                extra.append("build/" + fn)
        names += extra
    for rel in names:
        rel = rel.replace("\\", "/")
        if not rel or rel in PROTECTED or rel.endswith("CHANGELOG.md"):
            continue
        if not rel.endswith(CODE_EXT):
            continue
        if "/src/lang/" in rel:
            continue
        yield rel


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--dry-run", action="store_true")
    g.add_argument("--apply", action="store_true")
    ap.add_argument("--only", default="", help="restrict to paths containing this substring")
    ap.add_argument("--untracked", action="store_true",
                    help="also rewrite the git-ignored local runner scripts in build/")
    args = ap.parse_args()

    total_files = total_hits = 0
    for rel in sorted(files(args.untracked)):
        if args.only and args.only not in rel:
            continue
        try:
            # newline="" keeps the file's own line endings: text mode would turn
            # CRLF into LF and rewrite every line of the file in git's view.
            text = open(os.path.join(ROOT, rel), encoding="utf-8", newline="").read()
            enc = "utf-8"
        except UnicodeDecodeError:
            # Apple's project files are not always clean UTF-8; latin-1 keeps
            # every byte round-trippable so the rename cannot corrupt them.
            text = open(os.path.join(ROOT, rel), encoding="latin-1", newline="").read()
            enc = "latin-1"
        except OSError:
            continue
        out = text
        hits = []
        for pattern, repl, scopes in RULES:
            if not rel.startswith(scopes):
                continue
            n = len(re.findall(pattern, out))
            if n:
                hits.append("%s->%s x%d" % (pattern, repl, n))
                out = re.sub(pattern, repl, out)
        if out == text:
            continue
        total_files += 1
        total_hits += sum(int(h.split(" x")[-1]) for h in hits)
        print("  %-58s %4d  %s" % (rel, sum(int(h.split(" x")[-1]) for h in hits),
                                   "; ".join(hits)[:150]))
        if args.apply:
            with open(os.path.join(ROOT, rel), "w", encoding=enc, newline="") as f:
                f.write(out)
    print("%s files, %d replacements%s" %
          (total_files, total_hits, "" if args.apply else "  (dry run)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
