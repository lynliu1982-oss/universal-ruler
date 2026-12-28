import json, os, sys, time, urllib.request, urllib.error
import jwt

KEY_ID = os.environ["ASC_KEY_ID"]
ISSUER = os.environ["ASC_ISSUER_ID"]
PRIV = os.environ["ASC_PRIVATE_KEY"]
APP_ID = "6842782412"
GROUP_ID = "6b9c8578-0846-4d78-9791-cddea037e2df"  # 万能尺 内部测试
VERSION = sys.argv[1]
BASE = "https://api.appstoreconnect.apple.com"

def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      PRIV, algorithm="ES256", headers={"kid": KEY_ID, "typ": "JWT"})

def api(method, path, body=None):
    req = urllib.request.Request(BASE + path, data=json.dumps(body).encode() if body is not None else None,
                                 method=method, headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        raw = r.read().decode()
        return r.status, (json.loads(raw) if raw else {})

def safe_get(path):
    for _ in range(3):
        try:
            return api("GET", path)[1]
        except Exception as e:
            print("GET retry", e)
            time.sleep(5)
    return None

build = None
for _ in range(90):
    d = safe_get(f"/v1/apps/{APP_ID}/builds?limit=50")
    if d:
        for b in d["data"]:
            if b["attributes"].get("version") == VERSION:
                build = b
    if build and build["attributes"].get("processingState") == "VALID":
        break
    build = None
    time.sleep(10)
if not build:
    print("build", VERSION, "not VALID in time (network or processing); build still uploaded")
    sys.exit(0)
bid = build["id"]
print("found build", VERSION, bid)
try:
    try:
        print("add to group", api("POST", f"/v1/betaGroups/{GROUP_ID}/relationships/builds", {"data": [{"type": "builds", "id": bid}]}))
    except Exception as e:
        print("add to group failed", e)
except urllib.error.HTTPError as e:
    print("add group failed", e.code, e.read().decode()[:200])
if VERSION == "146":
    for _ in range(30):
        group = safe_get(f"/v1/betaGroups/{GROUP_ID}/builds?limit=100") or {}
        detail = safe_get(f"/v1/builds/{bid}/buildBetaDetail") or {}
        state = detail.get("data", {}).get("attributes", {}).get("internalBuildState")
        print("Internal beta state", state)
        if state == "IN_BETA_TESTING" and any(b["id"] == bid for b in group.get("data", [])):
            print("Verified internal group for build", VERSION)
            sys.exit(0)
        time.sleep(10)
    sys.exit("Internal test status unconfirmed")
# 撤掉更早的未过期构建
d = safe_get(f"/v1/apps/{APP_ID}/builds?limit=50") or {"data": []}
for b in d["data"]:
    a = b["attributes"]
    if b["id"] != bid and not a.get("expired") and a.get("processingState") == "VALID":
        try:
            print("expire", a.get("version"), api("PATCH", f"/v1/builds/{b['id']}", {"data": {"type": "builds", "id": b["id"], "attributes": {"expired": True}}})[0])
        except urllib.error.HTTPError as e:
            print("expire failed", a.get("version"), e.code)
