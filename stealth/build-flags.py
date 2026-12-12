#!/usr/bin/env python3
r"""
stealth/build-flags.py - the compile-time half of the anti-detection contract.

A release build still carries, in plain rodata, the *source path* of every panic
site and every `file!()` / `module_path!()` / `#[track_caller]` location. Our
tree's logging macros (hostbase's `allow_err!`) and flexi_logger's opt_format
print those at run time, so they are not debug leftovers a `strip = true` can
remove: they are ordinary string literals, and they say two things a scanner
can key on - the machine they were built on (`C:\Users\<name>\.cargo\registry\
src\index.crates.io-...\tokio-1.44.2\src\...`) and the project (`...rustdesk...`).

`-Z` remap (`--remap-path-prefix`) is the supported way to remove them: rustc
rewrites the prefix it records for source paths, so the strings come out as
`/rc\registry\src\...` the way an official CI build's do.

This script is the single place that decides which roots get remapped to which
neutral prefixes, and it merges the result with the `rustflags` the repo's own
`.cargo/config.toml` carries. That merge is not cosmetic: rustc-flag sources do
not stack - once `RUSTFLAGS`/`CARGO_ENCODED_RUSTFLAGS` is set, the
`[target.<triple>] rustflags` table in `.cargo/config.toml` is *not* applied,
so the `-Ctarget-feature=+crt-static` this project needs for a static windows
binary would silently disappear (measured on rustc 1.75 with
`build/probe-remap-20261212.ps1`).

Prints one rustc flag per line on stdout; the caller joins them:

  powershell:  $env:CARGO_ENCODED_RUSTFLAGS =
                 ((& python stealth/build-flags.py --triple x86_64-pc-windows-msvc) -join [char]0x1f)
  bash      :  mapfile -t FL < <(python3 stealth/build-flags.py --triple "$T")
               export CARGO_ENCODED_RUSTFLAGS="$(IFS=$'\\x1f'; echo "${FL[*]}")"

ASCII only.
"""

import argparse
import os
import sys

# Neutral prefixes. Deliberately short, slash-separated and machine-free, so the
# result looks like a normal reproducible build rather than a personal checkout:
# an official rust release, for instance, records `/rustc/<hash>/library/std/..`.
#
# Order is by specificity, and the caller emits the *shortest* root first: rustc
# applies the **last** matching `--remap-path-prefix`, so a general root written
# after a specific one silently wins and leaves the specific path's banned tail
# behind (`/u\.cargo\registry\...` instead of `/rc\registry\...` -- measured with
# build/probe-remap-order-20261212.ps1 on rustc 1.75, both orders).
PREFIX_OF = [
    ("cargo", "/rc"),          # the whole registry + git checkouts
    ("workspace", "/b"),       # this checkout
    ("home", "/u"),
    ("rustup", "/rs"),
    ("vcpkg", "/vc"),
    ("ndk", "/nd"),
    ("android", "/as"),
    ("flutter", "/fl"),
    ("prog64", "/pf"),
    ("prog32", "/p8"),
    ("wkits", "/wk"),
    ("msvc", "/mt"),
    ("temp", "/at"),
]

ENV_SOURCES = {
    # key -> environment variables to try, in order
    "cargo": ["CARGO_HOME"],
    "home": ["HOME", "USERPROFILE"],
    "rustup": ["RUSTUP_HOME"],
    "vcpkg": ["VCPKG_ROOT", "VCPKG_INSTALLATION_ROOT", "VCPKG_INSTALLED_ROOT"],
    "ndk": ["ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME"],
    "android": ["ANDROID_SDK_ROOT", "ANDROID_HOME"],
    "flutter": ["FLUTTER_ROOT"],
    "prog64": ["ProgramFiles"],
    "prog32": ["ProgramFiles(x86)", "ProgramW6432"],
    "wkits": ["WindowsSdkDir"],
    "msvc": ["VCToolsInstallDir"],
    "temp": ["TEMP", "TMP", "TMPDIR", "LOCALAPPDATA"],
}


def load_config_rustflags(tree, triple):
    """The repo's own `.cargo/config.toml` rustflags for this target.

    Set as an environment variable, `RUSTFLAGS`/`CARGO_ENCODED_RUSTFLAGS`
    replaces the config table, so anything the config would have added has to be
    repeated here or it is lost: `libs/scrap` and the windows binaries depend on
    `-Ctarget-feature=+crt-static`, and the macos runner needs its `-sectcreate`
    link arg. `[build] rustflags`, `[target.<triple>]` and `[target.'cfg(...)']`
    entries that match the triple are all collected.
    """
    path = os.path.join(tree, ".cargo", "config.toml")
    if not os.path.exists(path):
        return []
    try:
        import tomllib
    except ImportError:
        sys.stderr.write(
            "build-flags.py: python 3.11+ (tomllib) is required to merge "
            ".cargo/config.toml rustflags; refusing to drop them silently\n")
        sys.exit(2)
    with open(path, "rb") as f:
        cfg = tomllib.load(f)
    out = list(cfg.get("build", {}).get("rustflags", []))
    target = cfg.get("target", {}) or {}
    family = ("windows" if "windows" in triple else
              "macos" if triple.endswith("apple-darwin") else
              "linux" if "linux" in triple else "")
    for key, table in target.items():
        if not isinstance(table, dict) or "rustflags" not in table:
            continue
        key = key.strip("'\"")
        if key == triple or (family and ("target_os=\"%s\"" % family) in key):
            out.extend(table["rustflags"])
    return out


def existing_flags():
    """Flags someone already asked for, so wrapping them must not lose them."""
    enc = os.environ.get("CARGO_ENCODED_RUSTFLAGS", "")
    if enc:
        return [f for f in enc.split("\x1f") if f]
    return [f for f in os.environ.get("RUSTFLAGS", "").split() if f]


def remap_roots(tree):
    roots = {}
    # cargo's own defaults, for the common case where neither variable is set:
    # the registry lives under `$HOME/.cargo`, and that is the single biggest
    # source of absolute paths in a rust binary.
    home = next((os.environ[v] for v in ENV_SOURCES["home"] if os.environ.get(v)), "")
    defaults = {"cargo": os.path.join(home, ".cargo") if home else "",
                "rustup": os.path.join(home, ".rustup") if home else ""}
    for key, prefix in PREFIX_OF:
        if key not in ENV_SOURCES:
            continue  # `workspace` is added from --tree below, not from the environment
        val = defaults.get(key, "")
        for var in ENV_SOURCES[key]:
            if os.environ.get(var):
                val = os.environ[var]
                break
        if not val:
            continue
        val = os.path.normpath(val)
        if not os.path.isdir(val):
            continue
        roots[val] = prefix
    # the checkout itself, whether or not any env var points at it
    roots[os.path.normpath(tree)] = PREFIX_OF[1][1]
    return roots


def host_triple():
    """Ask the toolchain what it builds for. The triple only matters for merging
    `.cargo/config.toml` entries (the remap roots are the same for every
    target), so a cross-compiled leg should still pass its own `--triple`."""
    import subprocess
    out = subprocess.run(["rustc", "-Vv"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if line.startswith("host: "):
            return line.split(" ", 1)[1].strip()
    return ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tree", default=os.getcwd(), help="workspace root (default: cwd)")
    ap.add_argument("--triple", default="", help="cargo target triple being built "
                                                "(default: this toolchain's host triple)")
    ap.add_argument("--github-env", action="store_true",
                    help="append CARGO_ENCODED_RUSTFLAGS to the file named by $GITHUB_ENV "
                         "instead of printing the flags (a CI job then exports them once)")
    ap.add_argument("--no-remap", action="store_true", help="only merge config flags")
    ap.add_argument("--print-summary", action="store_true", help="human summary on stderr")
    args = ap.parse_args()

    triple = args.triple or host_triple()
    if not triple:
        sys.stderr.write("build-flags.py: no target triple (pass --triple)\n")
        sys.exit(2)

    tree = os.path.abspath(args.tree)
    flags = existing_flags()
    cfg = load_config_rustflags(tree, args.triple)
    flags += [f for f in cfg if f not in flags]

    roots = remap_roots(tree)
    # shortest root first: rustc honours the last matching prefix, so the specific
    # roots (`~/.cargo`, `~/.rustup`, the NDK inside the SDK) have to come *after*
    # the general one they live under, or `~` eats them and the banned tail
    # (`.cargo\registry`) survives inside the binary.
    if not args.no_remap:
        for root in sorted(roots, key=len):
            flags.append("--remap-path-prefix=%s=%s" % (root, roots[root]))

    if args.print_summary:
        sys.stderr.write("build-flags: triple=%s\n" % triple)
        sys.stderr.write("build-flags: config rustflags = %s\n" % (cfg or ["(none)"]))
        for root in sorted(roots, key=len):
            sys.stderr.write("build-flags:   remap %-46s -> %s\n" % (root, roots[root]))
        if args.no_remap:
            sys.stderr.write("build-flags: remap disabled\n")

    if args.github_env:
        # One env assignment for the whole job. The 0x1f separator is what cargo
        # itself defines for CARGO_ENCODED_RUSTFLAGS, and it is not a newline, so
        # the runner's env file survives it.
        gh = os.environ.get("GITHUB_ENV", "")
        if not gh:
            sys.stderr.write("build-flags.py: --github-env needs $GITHUB_ENV\n")
            sys.exit(2)
        with open(gh, "a", encoding="utf-8") as f:
            f.write("CARGO_ENCODED_RUSTFLAGS=%s\n" % "\x1f".join(flags))
        return 0

    for f in flags:
        if "\n" in f or "\x1f" in f:
            sys.stderr.write("build-flags: bad flag %r\n" % f)
            sys.exit(2)
        sys.stdout.write(f + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
