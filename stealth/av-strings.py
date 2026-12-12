#!/usr/bin/env python3
"""
stealth/av-strings.py - rewrite the brand words that survive as *strings*.

`stealth/av-rename.py` renames identifiers (library, FFI entries, exe, crate,
package names). This is the other half: sentences and names that live inside
string literals, which a scanner matches byte-for-byte just as happily:

  * translation keys. They are shipped verbatim in the tables under `src/lang/`
    *and* at every call site (`t("...")` in rust, `translate('...')` in dart),
    so a key rename has to move both sides at once. `src/lang.rs` renders the
    `%APP%` placeholder in the *result*, including for the fallback path where
    the key itself is the text (`translate_locale` -> `replace(&name)`), which
    is why brand-carrying sentence keys can safely become `%APP%` keys.
  * identifiers that are only ever used as strings: privacy-window class names,
    license signature prefixes, update artifact names, the android package id,
    github release URLs the updater parses.
  * user-visible URLs. A stealth build names no documentation host
    (`HOSTCORE_STEALTH_DOCS=none`), so an upstream help link has nothing to
    point at; the neutral value is the empty string, which the UI already hides.

Rules are literal, applied over the whole file (they are all phrases unique
enough that a plain replace cannot hit an identifier by accident), and this
script -- like av-rename.py -- names the old text in its own rule table, so it
excludes itself and stays re-runnable.

  python stealth/av-strings.py --dry-run
  python stealth/av-strings.py --apply

ASCII only.
"""

import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SELF = "stealth/av-strings.py"

SRC = ("src/", "libs/", "examples/")
FLUTTER = ("flutter/",)
CODE = ("src/", "libs/", "examples/", "flutter/")
EVERY = ("src/", "libs/", "examples/", "flutter/", "stealth/", "build/",
         ".github/workflows/", "res/", "build.py", "Cargo.toml", "build.rs")
# `libs/*/build.rs` still *names* the upstream fallbacks (a build that sets no
# identity gets them), so the neutralising rules must not touch them.
BUILD_RS = ("build.rs",)

# (regex, replacement, path-scopes)
RULES = [
    # 1. translation keys that spell the brand. Same rule on the table and the
    #    caller, so the lookup still resolves. `upgrade_rustdesk_server_pro` is
    #    also matched inside src/lang.rs, which special-cases that key prefix.
    (r"verify_rustdesk_password_tip", "verify_hostcore_password_tip", EVERY),
    (r"upgrade_rustdesk_server_pro", "upgrade_hostcore_server_pro", EVERY),
    (r"upgrade_remote_rustdesk_client", "upgrade_remote_hostcore_client", EVERY),

    # 2. sentence keys (the key *is* the English text) -> `%APP%`, so the app
    #    name stays a compile-time identity value everywhere a sentence names it.
    (r"About RustDesk", "About %APP%", EVERY),
    (r"RustDesk storage", "%APP% storage", EVERY),
    (r"Show RustDesk", "Show %APP%", EVERY),
    (r"Keep RustDesk background service", "Keep %APP% background service", EVERY),
    (r"RustDesk cannot reach the desktop session on the remote device, check that a "
     r"desktop session is running and that RustDesk can use it",
     "%APP% cannot reach the desktop session on the remote device, check that a "
     "desktop session is running and that %APP% can use it", EVERY),
    (r"RustDesk could not obtain a usable screen from the XDG Desktop Portal, the "
     r"PipeWire library may be too old",
     "%APP% could not obtain a usable screen from the XDG Desktop Portal, the "
     "PipeWire library may be too old", EVERY),
    (r"RustDesk could not load a GStreamer component needed for screen capture",
     "%APP% could not load a GStreamer component needed for screen capture", EVERY),

    # 3. deep-link scheme: the rust side already parses `Hostcore://`
    #    (av-rename.py rule 7); the dart side still *built* the old scheme, which
    #    was both a brand hit and a broken link. Kept lowercase on both sides:
    #    `Url::parse` lowercases the scheme, but the dart string comparisons do not.
    (r"rustdesk://", "hostcore://", FLUTTER),
    (r"Hostcore://", "hostcore://", SRC),

    # 4. names that exist only as strings (windows class, signatures, artifacts).
    (r"RustDeskPrivacyWindow", "HostcorePrivacyWindow", EVERY),
    (r"rustdesk-licensed-", "hostcore-licensed-", SRC),
    (r"rustdesk-unlicensed-", "hostcore-unlicensed-", SRC),
    (r"rustdesk-update\.json", "hostcore-update.json", SRC),
    (r"rustdesk-update\.exe", "hostcore-update.exe", SRC),
    (r"com\.example\.rustdesk-custom", "com.example.hostcore-custom", SRC),

    # 5. help / download / repo URLs, dart side. `Docs=none` means this build shows
    #    no documentation at all, so the neutral value is an empty url.
    #    Flutter is where those urls are *hardcoded*; on the rust side the same
    #    links are the docs/update-host identity (`HBB_IDENTITY_DOCS`,
    #    `HOSTCORE_STEALTH_UPDATE_HOST`), which a strict build bakes as `none` --
    #    rewriting rust literals here would only have hit `#[cfg(test)]` inputs.
    #    Scoped to the code, not to `res/`: the packaging scripts under res/
    #    *download* those URLs and would break, and they do not ship inside an
    #    artifact.
    (r"'https://rustdesk\.com[^']*'", "''", FLUTTER),
    (r"\"https://rustdesk\.com[^\"]*\"", '""', FLUTTER),
    # A bare quoted domain has to be handled before the bare word: replacing the word
    # inside `'rustdesk.com'` leaves four quote characters in a row, and dart reads the
    # first three as the start of a multi-line string -- a syntax error, not a rename.
    (r"'rustdesk\.com'", "''", FLUTTER),
    (r"\"rustdesk\.com\"", '""', FLUTTER),
    (r"rustdesk\.com", "''", FLUTTER),
    (r"'https://github\.com/rustdesk/rustdesk[^']*'", "''", FLUTTER),
    (r"\"https://github\.com/rustdesk/rustdesk[^\"]*\"", '""', FLUTTER),
    (r"\['rustdesk', 'rustdesk', 'releases', 'tag'", "['hostcore', 'hostcore', 'releases', 'tag'", FLUTTER),
    (r"is not a RustDesk release tag URL", "is not a release tag URL", SRC),

    # 6. product words that reach rodata through a plain literal rather than `t()`,
    #    so `%APP%` would not be substituted -- these become the compiled app name
    #    at the call site instead.
    (r'\.with_title\("RustDesk whiteboard"\)',
     r'.with_title(format!("{} whiteboard", crate::get_app_name()))', SRC),

    # 7. names flutter/kotlin build for *their own* temp and marker files. Both
    #    halves live in this tree (kotlin writes them, dart/kotlin read them), so
    #    the rename is self-consistent; `classes.dex` carries the literals.
    (r"\.rustdesk-", ".hostcore-", FLUTTER),
    # the marker the login dialog uses for "the default (public) provider"; it is
    # only ever written and read in dart.
    (r"'rustdesk'", "'hostcore'", FLUTTER),
    # a debug line and the about-page label; neither is a translated key.
    (r"Start closing RustDesk\.\.\.", "Start closing the app...", FLUTTER),

    # 8. rust-side names that reach rodata through a plain literal rather than
    #    `t()` (log messages, helper-process names, staging/temp names, update
    #    metadata constants). `%APP%` is only substituted inside the translation
    #    tables, so these need the neutral spelling in the source itself. They are
    #    all written and read by this tree, and `#[cfg(test)]` inputs are renamed
    #    along with the production prefix, so the pair stays consistent.
    # Split rather than one bare `\.rustdesk`: the bare form also ate the tail of
    # `com.carriez.rustdesk`, upstream's *bundle id* token, which is a value the code
    # compares against (macOS template replacement, update package ids) and not one of
    # our own temp names. The bundle id is handled by the identity fields now
    # (`stealth::UPSTREAM_ORG`), so nothing should spell it, and the tests that do must
    # keep upstream's exact spelling.
    (r"\.rustdesk_", ".hostcore_", SRC),
    (r"\.rustdesk(update|download|mount|install|verified)", r".hostcore\1", SRC),
    (r"\brustdesk_", "hostcore_", SRC),
    (r"\brustdesk-", "hostcore-", SRC),
    # the update-metadata signature context is a domain-separation constant: our
    # builds both sign and verify, so renaming it only changes which builds can
    # read each other's metadata (upstream's public update server is not used by a
    # build that bakes no update host).
    (r'b"RustDesk update metadata v1', 'b"Hostcore update metadata v1', SRC),
    (r'UPDATE_APP: &str = "rustdesk"', 'UPDATE_APP: &str = "hostcore"', SRC),
    (r'PUBLIC_UPDATE_PACKAGE_ID: &str = "rustdesk"',
     'PUBLIC_UPDATE_PACKAGE_ID: &str = "hostcore"', SRC),
    # 9. names a user can see, or a helper's own file/marker names, that upstream
    #    spelled with the product word and that no identity field covers -- a message
    #    box caption, a log file, the idd helper's description text. They are written
    #    and read only by this tree, so the neutral spelling is self-consistent.
    (r'"RustDesk placeholder to clear the file clipboard"',
     '"placeholder to clear the file clipboard"', SRC),
    (r'let caption = "RustDesk Output"', 'let caption = "Service output"', SRC),
    (r'"RustDesk service control failed: {}"', '"service control failed: {}"', SRC),
    (r'bail!\("failed to find rustdesk main window process"\)',
     'bail!("failed to find the main window process")', SRC),
    (r'test_rustdesk\.log', 'test_hostcore.log', SRC),
    (r'L"RustDesk service control failed with Windows error %lu',
     'L"Service control failed with Windows error %lu', FLUTTER),
    (r'"rustdesk: Flutter window did not render its first frame, "',
     '"Flutter window did not render its first frame, "', FLUTTER),
    (r'"RustDeskIdd: "', '"HostcoreIdd: "', SRC),
    (r'L"RustDesk Idd Driver"', 'L"Hostcore Idd Driver"', SRC),
    (r'Please try: Reinstall RustDesk with the cert option\.',
     'Please try: Reinstall the app with the cert option.', SRC),
    #    the same sentence in its long form (`case 0xe0000247` in
    #    libs/virtual_display/dylib/src/win10/IddController.c:100, the "uninstall the
    #    device first" hint). Measured 2026-12-12: this one survived the rule above and
    #    shipped inside dylib_virtual_display.dll, which is why the bundle gate still
    #    had a brand-rustdesk hit there.
    (r'then reinstall RustDesk with the cert option\.',
     'then reinstall the app with the cert option.', SRC),

    # 9b. names that upstream wrote out as consts but that belong to the identity: the
    #     remote-printer package layout and the `--port-forward` usage line. They become
    #     *derived* values (the app name baked at compile time), which is what every
    #     other name in a stealth build does too, so no product word is left in the
    #     binary. Order inside this group matters: the const definition first, then its
    #     use sites, then the bare identifier.
    #     (Formatting is not reproduced exactly - the replacement is one line, the tree
    #     carries the rustfmt'd form. Semantics and the byte-level result are the same.)
    (r'const RD_DRIVER_INF_PATH: &str = '
     r'"drivers/RustDeskPrinterDriver/RustDeskPrinterDriver\.inf";',
     'fn rd_driver_inf_path() -> String { let app = hostbase::config::DEFAULT_APP_NAME; '
     'format!("drivers/{app}PrinterDriver/{app}PrinterDriver.inf") }', SRC),
    (r'"RustDesk v4 Printer Driver"',
     'format!("{} v4 Printer Driver", hostbase::config::DEFAULT_APP_NAME)', SRC),
    (r'use crate::RD_DRIVER_INF_PATH;',
     'let driver_inf = crate::rd_driver_inf_path();', SRC),
    (r'parent\.join\(RD_DRIVER_INF_PATH\)', 'parent.join(driver_inf.as_str())', SRC),
    (r'\bRD_DRIVER_INF_PATH\b', 'driver_inf', SRC),
    (r'handler\.on_error\("Invalid arguments, usage:<br><br> rustdesk --port-forward '
     r'remote-id listen-port remote-host remote-port"\);',
     'handler.on_error(&format!("Invalid arguments, usage:<br><br> {} --port-forward '
     'remote-id listen-port remote-host remote-port", crate::get_app_name()));', SRC),

    # 10. the macOS bundle id token. Upstream's plist templates are named by
    #     `com.carriez.rustdesk`, and the code has to spell that token to find it, so
    #     the generic temp-name rules above must not rewrite it -- the templates and the
    #     `expected_update_package_id` tests both compare against the exact spelling.
    (r"com\.carriez\.hostcore\b", "com.carriez.rustdesk", EVERY),

    # 11. dependency *source* addresses. `github.com/rustdesk-org/hwcodec` says where a
    #     third-party crate's source comes from; it is not a string in the artifact, and
    #     those repositories belong to upstream, so rule 8's `\brustdesk-` rewriting them
    #     makes cargo try to fetch a repository that does not exist. Measured: the
    #     2026-12-12 compile smoke died on
    #     `git fetch https://github.com/hostcore-org/hwcodec` exactly this way.
    #     Listed after rule 8 so a re-run repairs its own collateral and stays a no-op.
    (r"github\.com/hostcore-org/", "github.com/rustdesk-org/", EVERY),
    (r"github\.com/rustdesk/hostcore-server-pro",
     "github.com/rustdesk/rustdesk-server-pro", EVERY),
    (r"github\.com/rustdesk/hostcore-server\b", "github.com/rustdesk/rustdesk-server", EVERY),
    (r"github\.com/hostcore-org/HostcoreIddDriver",
     "github.com/rustdesk-org/RustDeskIddDriver", SRC),
    (r"the `hostcore-patches` branch", "the `rustdesk-patches` branch", SRC),
]

SKIP_NAMES = ("Cargo.lock", "pubspec.lock")
# spell the banned words on purpose (they are the scanner, not the scanned)
PROTECTED = ("build/av-gate.ps1", "build/strings-scan.ps1", "build/av-scan.ps1",
             "stealth/av-rename.py", "stealth/av-strings.py",
             "stealth/av-rules-check.py", "stealth/av-archive.py",
             # the census quotes the *upstream* spellings it is looking for (hwcodec's
             # `RUSTDESK_HWCODEC_*` env names), and renaming those quotes would make the
             # note describe a variable that does not exist
             "stealth/av-gitdeps-census.py",
             # same reason: this tool spells the banned words it rewrites
             "stealth/av-scrub.py",
             # also quotes the upstream spellings, as the names it detects
             "stealth/bridge-hygiene.ps1",
             "stealth/lang-brand-placeholder.py",
             "stealth/README.md", "stealth/REVIEW.md")
CODE_EXT = (".rs", ".dart", ".kt", ".java", ".cpp", ".cc", ".c", ".h", ".hpp",
            ".swift", ".txt", ".cmake", ".gradle", ".ps1", ".sh", ".py", ".yml",
            ".yaml", ".toml", ".rc", ".inf", ".nsi", ".xml", ".pbxproj")


def files(include_untracked):
    import subprocess
    out = subprocess.run(["git", "-C", ROOT, "ls-files", "-z"],
                         capture_output=True).stdout.decode("utf-8", "replace")
    names = out.split("\0")
    if include_untracked:
        extra = []
        bdir = os.path.join(ROOT, "build")
        if os.path.isdir(bdir):
            for fn in os.listdir(bdir):
                p = os.path.join(bdir, fn)
                if os.path.isfile(p) and fn.endswith((".ps1", ".py", ".sh")):
                    extra.append("build/" + fn)
        names += extra
    for rel in names:
        rel = rel.replace("\\", "/")
        if not rel or rel in PROTECTED or rel in SKIP_NAMES:
            continue
        if not rel.endswith(CODE_EXT):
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
            text = open(os.path.join(ROOT, rel), encoding="utf-8", newline="").read()
            enc = "utf-8"
        except UnicodeDecodeError:
            text = open(os.path.join(ROOT, rel), encoding="latin-1", newline="").read()
            enc = "latin-1"
        except OSError:
            continue
        out = text
        hits = []
        for pattern, repl, scopes in RULES:
            if not rel.startswith(scopes):
                continue
            if scopes == CODE and rel.endswith(BUILD_RS):
                # `libs/*/build.rs` and `build.rs` hold the *fallback* identity
                # values a build uses when nothing is baked; neutralising them
                # here would make the fallback meaningless, and they are not
                # linked into an artifact.
                continue
            n = len(re.findall(pattern, out))
            if n:
                hits.append("%s->%s x%d" % (pattern[:40], repl[:30], n))
                out = re.sub(pattern, repl, out)
        if out == text:
            continue
        total_files += 1
        total_hits += sum(int(h.split(" x")[-1]) for h in hits)
        print("  %-58s %4d  %s" % (rel, sum(int(h.split(" x")[-1]) for h in hits),
                                   "; ".join(hits)[:150]))
        if args.apply:
            open(os.path.join(ROOT, rel), "w", encoding=enc, newline="").write(out)
    print("%d files, %d replacements%s" % (total_files, total_hits,
                                           "" if args.apply else "  (dry run)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
