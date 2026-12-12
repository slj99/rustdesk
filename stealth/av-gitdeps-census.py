"""Which brand spellings live inside the *vendored* dependency checkouts.

Those sources are compiled into our binaries, so a string like
`RUSTDESK_HWCODEC_NVENC_GPU` (an environment variable hwcodec reads) ships in the
artifact even though no file in this repository contains it. Prints, per checkout, the
lines carrying the banned words, so the size and the shape of the residual is visible
before deciding whether to patch it.

Run:  python stealth/av-gitdeps-census.py [checkout-dir ...]
"""
import os
import re
import sys

DEFAULTS = [
    os.path.join(os.environ.get("CARGO_HOME", os.path.expanduser("~/.cargo")),
                 "git", "checkouts"),
]
PAT = re.compile(r"(?i)rustdesk|carriez")


def checkouts(dirs):
    for d in dirs:
        if not os.path.isdir(d):
            print("  (missing) %s" % d)
            continue
        for repo in sorted(os.listdir(d)):
            for rev in sorted(os.listdir(os.path.join(d, repo))):
                root = os.path.join(d, repo, rev)
                yield repo, rev, root


def main() -> int:
    dirs = sys.argv[1:] or DEFAULTS
    total = 0
    for repo, rev, root in checkouts(dirs):
        hits = []
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [x for x in dirnames if x not in (".git", "target")]
            for fn in filenames:
                if not fn.endswith((".rs", ".toml", ".c", ".h", ".cc", ".cpp",
                                    ".py", ".txt")):
                    continue
                p = os.path.join(dirpath, fn)
                try:
                    data = open(p, "rb").read()
                except OSError:
                    continue
                ms = PAT.findall(data.decode("utf-8", "replace"))
                if ms:
                    text = data.decode("utf-8", "replace").split("\n")
                    shown = [l.strip()[:110] for l in text if PAT.search(l)][:6]
                    hits.append((os.path.relpath(p, root), len(ms), shown))
        if not hits:
            continue
        print("%s (%s)" % (repo, rev[:12]))
        for rel, n, shown in sorted(hits, key=lambda x: -x[1]):
            print("   %-58s %d" % (rel, n))
            for s in shown:
                print("        | %s" % s.encode("ascii", "replace").decode())
            total += n
    print("total brand spellings inside dependency sources = %d" % total)
    return 0


if __name__ == "__main__":
    sys.exit(main())
