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
editable = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"}
version = next((v for v in versions if v["attributes"].get("versionString") in {"1.0", "1.0.0"} and
                v["attributes"].get("appStoreState") in editable), None)
if version is None:
    print("No editable 1.0 iOS store listing. Artwork remains in the repository.")
    raise SystemExit(0)
version_id = version["id"]
localizations = api("GET", f"/v1/appStoreVersions/{version_id}/appStoreVersionLocalizations?limit=50")["data"]
print("Existing listing locales:", [l["attributes"]["locale"] for l in localizations], flush=True)
locale = next((l for l in localizations if l["attributes"]["locale"] == "en-US"), None)
if locale is None:
    locale = next((l for l in localizations if l["attributes"]["locale"].startswith("en-")), None)
if locale is None:
    locale = api("POST", "/v1/appStoreVersionLocalizations", {"data": {
        "type": "appStoreVersionLocalizations", "attributes": {"locale": "en-US"},
        "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}}}}})["data"]
    print("Created English US draft localization for marketing screenshots.", flush=True)
print("Using editable listing", version["attributes"]["versionString"], "locale", locale["attributes"]["locale"], flush=True)
lid = locale["id"]
sets = api("GET", f"/v1/appStoreVersionLocalizations/{lid}/appScreenshotSets?limit=50")["data"]
target = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == DISPLAY_TYPE), None)
if target is None:
    target = api("POST", "/v1/appScreenshotSets", {
        "data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": DISPLAY_TYPE},
                 "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": lid}}}}})["data"]
sid = target["id"]
existing = api("GET", f"/v1/appScreenshotSets/{sid}/appScreenshots?limit=50")["data"]
checksums = {s["attributes"].get("sourceFileChecksum") for s in existing}
todo = [(p, p.read_bytes()) for p in paths]
todo = [(p, data) for p, data in todo if hashlib.md5(data).hexdigest() not in checksums]
if len(existing) + len(todo) > 10:
    print(f"{len(existing)} existing images; adding {len(todo)} exceeds listing limit. Existing screenshots unchanged.")
    raise SystemExit(0)
uploaded = []
for p, data in todo:
    item = api("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots",
        "attributes": {"fileName": p.name, "fileSize": len(data)},
        "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": sid}}}}})["data"]
    iid = item["id"]
    for op in item["attributes"]["uploadOperations"]:
        offset, length = op["offset"], op["length"]
        req = urllib.request.Request(op["url"], data=data[offset:offset+length], method=op["method"],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        try:
            with urllib.request.urlopen(req, timeout=90) as resp:
                if not 200 <= resp.status < 300:
                    raise RuntimeError("Asset transfer failed")
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f"Asset transfer failed: HTTP {exc.code}") from None
    api("PATCH", f"/v1/appScreenshots/{iid}", {"data": {"type": "appScreenshots", "id": iid,
        "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    uploaded.append((p.name, iid))
    print("Committed", p.name, flush=True)
for name, iid in uploaded:
    for _ in range(30):
        state = api("GET", f"/v1/appScreenshots/{iid}")["data"]["attributes"]["assetDeliveryState"]["state"]
        if state == "COMPLETE":
            print("Verified", name, state, flush=True)
            break
        if state == "FAILED":
            raise RuntimeError(name + " processing failed")
        time.sleep(5)
    else:
        print(name, "still processing", flush=True)
print("Artwork upload complete", len(uploaded), "new images; existing artwork preserved.")
