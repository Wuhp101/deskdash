"""Exercise the compiled diagnostic against isolated synthetic iCloud folders."""
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

def check(tool, mode):
    root = Path(tempfile.mkdtemp(dir=".build")).resolve()
    cloud = root / "Library/Mobile Documents"
    channel = cloud / "com~apple~CloudDocs/deskdash Updates"
    phone = cloud / "iCloud~example~deskdash/Documents"
    now = int(time.time())
    def write(path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))

    write(channel / "latest.json", dict(build=12, sha256="a"*64))
    for i in range(3):
        identity = f"{i:016x}"
        variant = mode if i == 1 else ""
        sample = dict(version=1, id=identity, name="private-sample",
                      written=(now - (1200 if variant == "stale" else 5))*1000,
                      phoneDelivery="relayed" if variant == "relay" else "direct",
                      build=dict(commit="abcdef1" if variant == "revision" else "abcdef0",
                                 date=(now-3600)*1000, release=11 if variant == "running" else 12))
        write(phone / (identity + ".json"), sample)
        if variant == "duplicate":
            write(phone / (identity + " 2.json"), sample)
        if variant != "missing":
            write(channel / "receipts" / (identity + ".json"),
                  dict(outcome="restored" if variant == "rollback" else "installed",
                       checked=now-978307200-300, build=12))
    read = datetime.datetime.fromtimestamp(now-(1800 if mode == "old" else 10), datetime.timezone.utc)
    write(phone / "settings/phone-seen.json",
          dict(read=read.strftime("%Y-%m-%dT%H:%M:%SZ"), macs=3, build="abcdef0",
               version="1.2.2" if mode == "phone" else "1.2.3",
               counts=dict(direct=3, relayed=0, unknown=0, stale=0, pending=int(mode == "pending"),
                           problems=0, matchingDirect=2 if mode == "partial" else 3, unversionedDirect=0)))
    if mode in ("indexPending", "receiptPending", "phonePending"):
        marker = {"indexPending":channel / ".latest.json.icloud",
                  "receiptPending":channel / "receipts/.0000000000000001.json.icloud",
                  "phonePending":phone / "settings/.phone-seen.json.icloud"}[mode]
        marker.touch()
    env = dict(os.environ, DESKDASH_HOME=str(root), DESKDASH_PHONE_BUNDLE_ID="example.deskdash")
    result = subprocess.run([tool, "3", "abcdef0", "1.2.3"], env=env, text=True, capture_output=True)
    assert result.returncode == (0 if mode == "ok" else 3), (mode, result.stdout)
    assert all(value not in result.stdout + result.stderr for value in
               ("private-sample", "0000000000000001", str(root))), mode

for mode in ("ok", "stale", "relay", "missing", "revision", "running", "old", "phone", "pending",
             "partial", "duplicate", "rollback", "indexPending", "receiptPending", "phonePending"):
    check(sys.argv[1], mode)
print("PASS: 15 isolated fleet snapshots")
