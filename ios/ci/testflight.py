"""Legt die interne TestFlight-Gruppe an und trägt alle Team-Mitglieder als Tester ein."""
import json, os, time, urllib.request, urllib.error
import jwt

key_id = os.environ["ASC_KEY_ID"].strip()
key = open(os.path.join(os.environ["RUNNER_TEMP"], "AuthKey_" + key_id + ".p8")).read()
token = jwt.encode({"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": int(time.time()), "exp": int(time.time()) + 1200,
                    "aud": "appstoreconnect-v1"}, key, algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})

def call(method, path, body=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read(); return r.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read(); return e.code, json.loads(raw) if raw else {}

st, j = call("GET", "/v1/apps?filter[bundleId]=de.benvoemel.nutrac")
app = j["data"][0]["id"]
st, j = call("GET", f"/v1/apps/{app}/betaGroups?limit=50")
grp = next((g for g in j.get("data", []) if g["attributes"].get("isInternalGroup")), None)
if not grp:
    st, j = call("POST", "/v1/betaGroups", {"data": {"type": "betaGroups",
        "attributes": {"name": "Ich", "isInternalGroup": True, "hasAccessToAllBuilds": True},
        "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})
    print("Gruppe:", st, "" if st in (200, 201) else json.dumps(j)[:400])
    grp = j.get("data")
else:
    print("Gruppe vorhanden:", grp["attributes"]["name"])
if not grp:
    raise SystemExit(1)

st, j = call("GET", "/v1/users?limit=50")
print("Team-Mitglieder:", len(j.get("data", [])))
for u in j.get("data", []):
    a = u["attributes"]
    st2, j2 = call("POST", "/v1/betaTesters", {"data": {"type": "betaTesters",
        "attributes": {"email": a["username"], "firstName": a.get("firstName") or "", "lastName": a.get("lastName") or ""},
        "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": grp["id"]}]}}}})
    print("Tester", (a.get("firstName") or "") + ":", st2, "" if st2 in (200, 201) else json.dumps(j2.get("errors", j2))[:300])

st, j = call("GET", f"/v1/builds?filter[app]={app}&sort=-uploadedDate&limit=3")
for b in j.get("data", []):
    print("Build", b["attributes"]["version"], "Status:", b["attributes"]["processingState"])

# Einladung (erneut) senden und Status zeigen
st, j = call("GET", f"/v1/betaTesters?filter[apps]={app}&limit=20")
for t in j.get("data", []):
    a = t["attributes"]
    print("Tester-Status:", a.get("firstName"), a.get("state"), a.get("inviteType"))
    st2, j2 = call("POST", "/v1/betaTesterInvitations", {"data": {"type": "betaTesterInvitations",
        "relationships": {"app": {"data": {"type": "apps", "id": app}}, "betaTester": {"data": {"type": "betaTesters", "id": t["id"]}}}}})
    print("Einladung gesendet:", st2, "" if st2 in (200, 201) else json.dumps(j2.get("errors", j2))[:300])
st, j = call("GET", f"/v1/betaGroups/{grp['id']}/builds?limit=5")
print("Builds in Gruppe:", [b["attributes"]["version"] for b in j.get("data", [])])
st, j = call("GET", f"/v1/builds?filter[app]={app}&sort=-uploadedDate&limit=1&include=buildBetaDetail")
for inc in j.get("included", []):
    print("Beta-Status:", inc["attributes"])
