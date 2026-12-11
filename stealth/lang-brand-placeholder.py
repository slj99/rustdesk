"""Replace the product name in the *values* of the compiled-in translation tables
with the `%APP%` placeholder, leaving the keys alone.

Keys are looked up by the literal English text the caller passes, so a key such as
("About RustDesk", "About RustDesk") must keep its key; only the value is rewritten.
`src/lang.rs` substitutes the build's app name for `%APP%` when it renders a string,
so the binary no longer carries the upstream name anywhere in the tables.
"""
import re
import sys

PLACEHOLDER = "%APP%"
# ("key", "value"),  -- the key never contains a quote, the value may contain \" ones
ENTRY = re.compile(r'^(\s*\("[^"]*",\s+")(.*)$')


def convert(path: str) -> int:
    with open(path, encoding="utf-8") as handle:
        lines = handle.readlines()
    changed = 0
    for index, line in enumerate(lines):
        match = ENTRY.match(line)
        if not match:
            if "RustDesk" in line:
                print(f"{path}:{index + 1}: unexpected shape, skipped: {line.strip()}")
            continue
        head, tail = match.group(1), match.group(2)
        if "RustDesk" not in tail:
            continue
        lines[index] = head + tail.replace("RustDesk", PLACEHOLDER) + (
            "\n" if line.endswith("\n") else ""
        )
        changed += 1
    with open(path, "w", encoding="utf-8", newline="") as handle:
        handle.writelines(lines)
    return changed


if __name__ == "__main__":
    total = 0
    for path in sys.argv[1:]:
        count = convert(path)
        print(f"{path}: {count} lines rewritten")
        total += count
    print(f"total {total}")
