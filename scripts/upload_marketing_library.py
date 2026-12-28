"""Upload the approved English marketing artwork to the editable iOS store listing.
No App Review submission, no replacements or deletion of existing artwork.
"""
import hashlib
import json
import os
import pathlib
import time
import urllib.error
import urllib.request
import jwt

BASE = "https://api.appstoreconnect.apple.com"
APP_ID = "6842782412"
DISPLAY_TYPE = "APP_IPHONE_67"
ROOT = pathlib.Path("marketing/app-store/en-US")
paths = sorted(ROOT.glob("*.jpg"))
assert len(paths) == 7

def api(method, path, body=None):
    now = int(time.time())
    token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now,
                         "exp": now + 900, "aud": "appstoreconnect-v1"},
                       os.environ["ASC_PRIVATE_KEY"], algorithm="ES256",
                       headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})
    req = urllib.request.Request(BASE + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        print(method, path.split("?")[0], "HTTP", exc.code, exc.read().decode()[:1600], flush=True)
        raise RuntimeError("App Store Connect request failed") from None

versions = api("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]=IOS&limit=50")["data"]
print("iOS listing versions:", [(v["attributes"].get("versionString"), v["attributes"].get("appStoreState"), v["attributes"].get("appVersionState")) for v in versions], flush=True)
library = api("GET", f"/v1/apps/{APP_ID}/assetLibrary")["data"]
lid = library["id"]
existing = api("GET", f"/v1/appAssetLibraries/{lid}/images?limit=200")["data"]
by_name = {x["attributes"].get("fileName"): x for x in existing}
uploaded = []
for p in paths:
    data = p.read_bytes()
    name = "universal-ruler-149-" + p.name
    if name in by_name:
        print("Already reserved:", name, by_name[name]["attributes"].get("state"))
        continue
    item = api("POST", "/v1/appAssetLibraryImages", {"data": {"type": "appAssetLibraryImages",
        "attributes": {"fileName": name, "fileSize": len(data)},
        "relationships": {"assetLibrary": {"data": {"type": "appAssetLibraries", "id": lid}}}}})["data"]
    iid = item["id"]
    for op in item["attributes"]["uploadOperations"]:
        offset, length = op["offset"], op["length"]
        req = urllib.request.Request(op["url"], data=data[offset:offset+length], method=op["method"],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:
                if not 200 <= resp.status < 300: raise RuntimeError("Asset transfer failed")
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f"Asset transfer failed: HTTP {exc.code}") from None
    api("PATCH", f"/v1/appAssetLibraryImages/{iid}", {"data": {"type": "appAssetLibraryImages", "id": iid,
        "attributes": {"uploaded": True}}})
    uploaded.append((name, iid))
    print("Committed", name, flush=True)
for name, iid in uploaded:
    a = api("GET", f"/v1/appAssetLibraryImages/{iid}")["data"]["attributes"]
    print("Asset", name, "state", a.get("state"), flush=True)
print("Asset library upload complete", len(uploaded), "new images.", flush=True)
