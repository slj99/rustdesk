"""Self-check for the string rename rules in stealth/av-strings.py.

Run from the repository root:  python stealth/av-rules-check.py

Each case is (a file path, the upstream spelling as it appears in the v1.5.5 sources,
a string that must appear after the rules, a string that must not). The rule table is a
long list of regexes applied to whole files in order, so an ordering mistake shows up
only as a broken build or a shipped brand word -- both expensive to discover. Applying
the rules to these one-line cases catches it in a second.

The cases are the ones that had to be fixed by hand during the 2026-12-12 rename pass.
Keeping them here is what makes `stealth/av-strings.py --apply` the only mechanism
needed to reproduce that pass on a fresh tree.
"""
import importlib.util
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("av_strings",
                                               os.path.join(HERE, "av-strings.py"))
_av = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_av)

RULES = _av.RULES


def render(rel: str, text: str) -> str:
    """Apply the rule table exactly the way av-strings.py does when rewriting a file."""
    for pattern, repl, scopes in RULES:
        if not rel.startswith(scopes):
            continue
        if scopes == _av.CODE and rel.endswith(_av.BUILD_RS):
            continue
        text = re.sub(pattern, repl, text)
    return text


# (path, upstream spelling, must appear afterwards, must be gone afterwards)
CASES = [
    # --- temp / marker file prefixes. Split rules: the generic one must not eat the
    #     tail of the macOS bundle id token, which is a value the code compares against.
    ("src/platform/macos.rs", '.args(&["-d", "/tmp/.rustdeskupdate-root-XXXXXX"])',
     ".hostcoreupdate-root", ".rustdeskupdate"),
    ("src/server/wayland.rs", 'for prefix in &["file:///tmp/.rustdesk_", ',
     'tmp/.hostcore_",', ".rustdesk_"),
    ("src/platform/macos.rs", 's = s.replace("com.carriez.rustdesk", &bundleid);',
     "com.carriez.rustdesk", "com.carriez.hostcore"),
    ("src/manual_update.rs", 'const PUBLIC_MACOS_BUNDLE_ID: &str = "com.carriez.rustdesk";',
     "com.carriez.rustdesk", "com.carriez.hostcore"),

    # --- update metadata constants (a domain-separation value: our builds both sign
    #     and verify, so renaming only changes which builds read each other's metadata)
    ("src/update_metadata.rs", 'const UPDATE_APP: &str = "rustdesk";',
     'UPDATE_APP: &str = "hostcore"', "rustdesk"),
    ("src/update_metadata.rs", "const PUBLIC_UPDATE_PACKAGE_ID: &str = \"rustdesk\";",
     'PUBLIC_UPDATE_PACKAGE_ID: &str = "hostcore"', "rustdesk"),
    ("src/update_metadata.rs", 'let ctx = b"RustDesk update metadata v1";',
     'b"Hostcore update metadata v1', "RustDesk"),

    # --- user-visible strings that bypass the translation tables, so `%APP%` cannot
    #     help and the neutral spelling has to be in the source
    ("src/clipboard.rs", '"RustDesk placeholder to clear the file clipboard"',
     '"placeholder to clear the file clipboard"', "RustDesk"),
    ("src/platform/windows.rs", 'let caption = "RustDesk Output"',
     'let caption = "Service output"', "RustDesk"),
    ("src/platform/windows.rs", 'error!("RustDesk service control failed: {}",',
     '"service control failed: {}"', "RustDesk"),
    ("src/platform/windows.rs", 'bail!("failed to find rustdesk main window process");',
     '"failed to find the main window process"', "rustdesk"),
    ("src/platform/windows.cc", 'fopen("C:\\\\Windows\\\\temp\\\\test_rustdesk.log", "at")',
     "test_hostcore.log", "test_rustdesk.log"),
    ("flutter/windows/runner/service_control.h",
     'L"RustDesk service control failed with Windows error %lu\\n",',
     'L"Service control failed with Windows error %lu', "RustDesk"),
    ("flutter/windows/runner/flutter_window.cpp",
     '"rustdesk: Flutter window did not render its first frame, "',
     '"Flutter window did not render its first frame, "', "rustdesk"),
    ("libs/virtual_display/dylib/src/win10/IddController.c",
     'const char* g_msgHeader = "RustDeskIdd: ";',
     '"HostcoreIdd: "', "RustDesk"),
    ("libs/virtual_display/dylib/src/win10/IddController.c",
     'PCWSTR description = L"RustDesk Idd Driver";',
     'L"Hostcore Idd Driver"', "RustDesk"),
    ("libs/virtual_display/dylib/src/win10/IddController.c",
     "Please try: Reinstall RustDesk with the cert option.",
     "Reinstall the app with the cert option", "RustDesk"),
    # the long form of that hint, which is the one that actually ships: measured on
    # 2026-12-12 inside dylib_virtual_display.dll, after the rule above had already
    # rewritten the short form
    ("libs/virtual_display/dylib/src/win10/IddController.c",
     '2. Uninstall "HostcoreIddDriver Device" in device manager, then reinstall '
     'RustDesk with the cert option.',
     "then reinstall the app with the cert option", "RustDesk"),

    # --- dart: a bare quoted domain must not become four quote characters, which dart
    #     reads as the start of a multi-line string (a syntax error, not a rename)
    ("flutter/lib/mobile/pages/settings_page.dart", "child: Text('rustdesk.com'),",
     "child: Text(''),", "''''"),
    ("flutter/lib/mobile/pages/settings_page.dart",
     "Text('https://rustdesk.com/docs/en/manual/mobile/#android')",
     "Text('')", "''''"),
    ("flutter/lib/common.dart", 'debugPrint("Start closing RustDesk...");',
     '"Start closing the app..."', "RustDesk"),

    # --- translation keys: the table and every call site have to move together
    ("src/lang/en.rs", '("verify_rustdesk_password_tip", "Wrong password"),',
     "verify_hostcore_password_tip", "verify_rustdesk_password_tip"),
    ("flutter/lib/common/widgets/dialog.dart",
     "descWidget(translate('verify_rustdesk_password_tip')),",
     "translate('verify_hostcore_password_tip')", "verify_rustdesk_password_tip"),

    # --- deep-link scheme
    ("flutter/lib/common.dart", '"Ignore rustdesk://config because x"',
     "hostcore://config", "rustdesk"),

    # --- 9b: identity-derived values for names upstream wrote out as consts
    ("libs/remote_printer/src/lib.rs",
     'const RD_DRIVER_INF_PATH: &str = '
     '"drivers/RustDeskPrinterDriver/RustDeskPrinterDriver.inf";',
     "fn rd_driver_inf_path() -> String", "RD_DRIVER_INF_PATH"),
    ("libs/remote_printer/src/lib.rs", '"RustDesk v4 Printer Driver"',
     "hostbase::config::DEFAULT_APP_NAME", "RustDesk"),
    ("libs/remote_printer/src/setup/setup.rs", "use crate::RD_DRIVER_INF_PATH;",
     "crate::rd_driver_inf_path()", "RD_DRIVER_INF_PATH"),
    ("libs/remote_printer/src/setup/setup.rs",
     "Some(parent) => parent.join(RD_DRIVER_INF_PATH),",
     "parent.join(driver_inf.as_str())", "RD_DRIVER_INF_PATH"),
    ("src/ui_session_interface.rs",
     'handler.on_error("Invalid arguments, usage:<br><br> rustdesk --port-forward '
     'remote-id listen-port remote-host remote-port");',
     "crate::get_app_name()", "rustdesk --port-forward"),
]


def main() -> int:
    bad = 0
    for rel, src, must, must_not in CASES:
        out = render(rel, src)
        problems = []
        if must and must not in out:
            problems.append("missing %r" % must)
        if must_not and must_not in out:
            problems.append("still has %r" % must_not)
        if problems:
            bad += 1
            print("FAIL  %s\n      in : %s\n      out: %s\n      %s"
                  % (rel, src.strip()[:100], out.strip()[:100], "; ".join(problems)))
        else:
            print("ok    %-46s %s" % (rel, out.strip()[:72]))
    print("cases = %d, failures = %d" % (len(CASES), bad))
    return 1 if bad or check_scrub() else 0


def check_scrub() -> int:
    """stealth/av-scrub.py: length preserving, and the gate's patterns find nothing after.

    The scrubber rewrites bytes *inside built binaries*, so a rule that changes the
    length or whose result still matches build/av-gate.ps1 is not a cosmetic bug: the
    first corrupts the file, the second means the gate still fails after scrubbing.
    The samples are the real shapes measured in the 2026-12-12 windows bundle - a
    plugin's compile line, an upstream author's home, the dart snapshot's source URI,
    a dart `hintText`, and the CI forms of the same paths.
    """
    spec = importlib.util.spec_from_file_location("av_scrub", os.path.join(HERE, "av-scrub.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    pairs = m.pairs(os.path.dirname(HERE))
    bad = 0
    for old, new in pairs:
        if len(old) != len(new):
            print("FAIL  av-scrub rule changes length: %r -> %r" % (old, new))
            bad += 1
    samples = [
        b'E:\\work\\rustdesk\\flutter\\windows\\flutter\\ephemeral\\.plugin_symlinks'
        b'\\flutter_gpu_texture_renderer\\windows\\texture_renderer_plugin.cc',
        b'C:\\Users\\kingtous\\Desktop\\mouse.png',
        b'file:///E:/work/rustdesk/flutter/.dart_tool/flutter_build/dart_plugin_registrant.dart',
        b'"hintText: 21118"',
        b'then reinstall RustDesk with the cert option',
        b'/home/runner/work/rustdesk/rustdesk/flutter/build/windows/x64/runner/Release',
    ]
    m._PAIRS_CACHE = pairs
    # the pattern table comes from build/av-gate.ps1; without it the loop below would
    # compare nothing and pass vacuously
    gpats = m.gate_patterns(os.path.dirname(HERE))
    if not gpats:
        print("FAIL  av-scrub.gate_patterns() found no build/av-gate.ps1")
        bad += 1
    for s in samples:
        out, _hits = m.scrub(s)
        if len(out) != len(s):
            print("FAIL  av-scrub changed the length of %r" % s[:60])
            bad += 1
        # only ask about the patterns that matched *before*, since a single sample
        # cannot satisfy the whole table anyway (and vcpkg/.cargo paths in archives are
        # stealth/av-archive.py's job, not this one's)
        for name, pat in gpats.items():
            if re.search(pat, s.decode("latin-1"), re.IGNORECASE) and \
                    re.search(pat, out.decode("latin-1"), re.IGNORECASE):
                print("FAIL  av-scrub left %s in %r" % (name, s[:60]))
                bad += 1
    if bad == 0:
        print("ok    %-46s %d pairs, %d samples clean"
              % ("stealth/av-scrub.py", len(pairs), len(samples)))
    return bad


if __name__ == "__main__":
    sys.exit(main())
