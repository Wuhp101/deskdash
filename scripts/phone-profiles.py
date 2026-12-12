#!/usr/bin/env python3
"""The provisioning profiles a device build of deskdash for iPhone signs with (scripts/build-phone.sh), made through
the App Store Connect API with the team's API key: the App IDs when they are missing, then a profile per ID for the
certificate this Mac holds and the iPhones named, reused while it is still valid and lists them all.

    phone-profiles.py --env FILE --kind adhoc|development --cert-sha1 SHA1 [--devices "Name,Name"] --out DIR ID...

FILE holds ASC_KEY_ID=, ASC_ISSUER_ID= and ASC_KEY_PATH= (the .p8), as release scripts keep them. It writes
DIR/<ID>.mobileprovision for each ID. Nothing secret is printed. Needs no package beyond Python and openssl.
"""
import argparse
import base64
import datetime
import hashlib
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1/"

parser = argparse.ArgumentParser()
parser.add_argument("--env", required=True)
parser.add_argument("--kind", choices=["adhoc", "development"], required=True)
parser.add_argument("--cert-sha1", required=True)
parser.add_argument("--devices", default="")
parser.add_argument("--out", required=True)
parser.add_argument("ids", nargs="+")
args = parser.parse_args()


def read_env(path):
    values = {}
    with open(os.path.expanduser(path)) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                values[k.strip()] = os.path.expanduser(v.strip().strip('"').strip("'"))
    return values


env = read_env(args.env)


def token():
    b64 = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
    head = b64(json.dumps({"alg": "ES256", "kid": env["ASC_KEY_ID"], "typ": "JWT"}).encode())
    now = int(time.time())
    body = b64(json.dumps({"iss": env["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}).encode())
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", env["ASC_KEY_PATH"]], input=head + b"." + body,
                         capture_output=True, check=True).stdout
    # The signature, from DER's two integers to ES256's 64 bytes.
    i = 3 if der[1] & 0x80 else 2
    parts = []
    for _ in range(2):
        n = der[i + 1]
        parts.append(der[i + 2:i + 2 + n].lstrip(b"\0").rjust(32, b"\0"))
        i += 2 + n
    return (head + b"." + body + b"." + b64(parts[0] + parts[1])).decode()


TOKEN = token()


def call(method, path, body=None):
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        try:
            detail = "; ".join(x.get("detail", x.get("title", "")) for x in json.loads(detail)["errors"])
        except Exception:
            pass
        sys.exit(f"phone-profiles: {method} {path.split('?')[0]}: {e.code} {detail}")


def get_all(path):
    out, url = [], path
    while url:
        page = call("GET", url)
        out += page.get("data", [])
        url = page.get("links", {}).get("next")
    return out


def q(params):
    return urllib.parse.urlencode(params, safe="[],")


# The App IDs.
bundle = {}
for ident in args.ids:
    found = [b for b in get_all("bundleIds?" + q({"filter[identifier]": ident, "limit": 200}))
             if b["attributes"]["identifier"] == ident]
    if found:
        bundle[ident] = found[0]["id"]
    else:
        name = "deskdash " + (ident.rsplit(".", 1)[-1] if ident != args.ids[0] else "app")
        made = call("POST", "bundleIds", {"data": {"type": "bundleIds", "attributes": {
            "identifier": ident, "name": name, "platform": "IOS"}}})
        bundle[ident] = made["data"]["id"]
        print(f"made the App ID {ident}")

# The certificate this Mac signs with.
types = "DISTRIBUTION,IOS_DISTRIBUTION" if args.kind == "adhoc" else "DEVELOPMENT,IOS_DEVELOPMENT"
cert = None
for c in get_all("certificates?" + q({"filter[certificateType]": types, "limit": 200})):
    content = base64.b64decode(c["attributes"]["certificateContent"])
    if hashlib.sha1(content).hexdigest().upper() == args.cert_sha1.upper():
        cert = c["id"]
if not cert:
    sys.exit("phone-profiles: the team has no certificate matching this Mac's signing identity")

# The iPhones: those named, or every enabled iPhone.
names = [n.strip() for n in args.devices.split(",") if n.strip()]
devices = []
for d in get_all("devices?" + q({"filter[platform]": "IOS", "filter[status]": "ENABLED", "limit": 200})):
    a = d["attributes"]
    if a.get("deviceClass") == "IPHONE" and (not names or a["name"] in names):
        devices.append(d["id"])
if not devices:
    sys.exit("phone-profiles: no registered iPhone matches " + (args.devices or "(any)"))

# A profile per ID: the one there if it is active, has this certificate and these iPhones, and lasts another month.
kind = "IOS_APP_ADHOC" if args.kind == "adhoc" else "IOS_APP_DEVELOPMENT"
os.makedirs(args.out, exist_ok=True)
soon = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=30)
for ident in args.ids:
    name = f"deskdash {args.kind} {ident}"
    content = None
    # A profile made before the App ID got iCloud stays "active" for a while without it: not that one.
    kinds = {c["attributes"].get("capabilityType") for c in get_all(f"bundleIds/{bundle[ident]}/bundleIdCapabilities")}
    icloud = "ICLOUD" in kinds
    if os.environ.get("PHONE_PROFILES_DEBUG"):
        print(ident, sorted(k or "" for k in kinds), file=sys.stderr)
    for p in get_all("profiles?" + q({"filter[name]": name, "include": "certificates,devices", "limit": 50})):
        a = p["attributes"]
        if a["name"] != name:  # the filter also matches longer names: the app's would take the widgets' profile
            continue
        rel = p.get("relationships", {})
        has = lambda r: {x["id"] for x in rel.get(r, {}).get("data", [])}
        expires = datetime.datetime.fromisoformat(a["expirationDate"].replace("Z", "+00:00"))
        current = not icloud or b"icloud-container-identifiers" in base64.b64decode(a["profileContent"])
        if (a["profileState"] == "ACTIVE" and expires > soon and cert in has("certificates") and set(devices) <= has("devices")
                and current):
            content = a["profileContent"]
        else:
            call("DELETE", f"profiles/{p['id']}")
    if not content:
        made = call("POST", "profiles", {"data": {"type": "profiles", "attributes": {"name": name, "profileType": kind},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle[ident]}},
                "certificates": {"data": [{"type": "certificates", "id": cert}]},
                "devices": {"data": [{"type": "devices", "id": d} for d in devices]}}}})
        content = made["data"]["attributes"]["profileContent"]
        print(f"made the profile {name} ({len(devices)} iPhone)")
    with open(os.path.join(args.out, ident + ".mobileprovision"), "wb") as f:
        f.write(base64.b64decode(content))
