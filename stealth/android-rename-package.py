"""Rewrite the Android kotlin package name.

Upstream keeps its classes in `com.carriez.hostcore_app`, which is the first
string a scanner of the apk sees (it is also the package name of the official
app). The classes live in a neutral package now; the *installed* package name of
the apk is `applicationId`, which `app/build.gradle` derives from the same
identity env the rust half reads.

Run from the repo root:  python stealth/android-rename-package.py
"""
import io
import os

ROOT = "flutter/android"
OLD = "com.carriez.hostcore_app"
NEW = "com.hostapp.core"

changed = []
for base, _dirs, files in os.walk(ROOT):
    for name in files:
        if not name.endswith(".kt"):
            continue
        path = os.path.join(base, name)
        text = io.open(path, encoding="utf-8", newline="").read()
        if OLD not in text:
            continue
        io.open(path, "w", encoding="utf-8", newline="").write(text.replace(OLD, NEW))
        changed.append(path)
print("rewritten files:", len(changed))
for p in changed:
    print("  " + p.replace("\\", "/"))
