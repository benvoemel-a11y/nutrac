"""Erstellt Verteilungs-Zertifikat und App-Store-Profile über die App Store Connect API
und installiert sie auf dem Build-Mac (ohne Xcodes automatische Signatur)."""
import base64, json, os, subprocess, time, urllib.parse, urllib.request, urllib.error
import jwt

T = os.environ["RUNNER_TEMP"]
key_id = os.environ["ASC_KEY_ID"].strip()
key = open(os.path.join(T, "AuthKey_" + key_id + ".p8")).read()
token = jwt.encode(
    {"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": int(time.time()), "exp": int(time.time()) + 1200, "aud": "appstoreconnect-v1"},
    key, algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})


def call(method, path, body=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return r.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, json.loads(raw) if raw else {}


def sh(*a):
    subprocess.run(a, check=True)


# 1) Zertifikat
pk = os.path.join(T, "dist.key")
csr = os.path.join(T, "dist.csr")
sh("openssl", "genrsa", "-out", pk, "2048")
sh("openssl", "req", "-new", "-key", pk, "-out", csr, "-subj", "/CN=Nutrac CI/C=DE")
csr_text = open(csr).read()
cert = None
for attempt in range(3):
    st, j = call("POST", "/v1/certificates", {"data": {"type": "certificates", "attributes": {"certificateType": "DISTRIBUTION", "csrContent": csr_text}}})
    if st in (200, 201):
        cert = j["data"]
        break
    print("Zertifikat:", st, json.dumps(j)[:400])
    # zu viele Zertifikate: das älteste von CI angelegte (sonst das älteste) entfernen
    st2, lst = call("GET", "/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=50")
    certs = sorted(lst.get("data", []), key=lambda c: c["attributes"].get("expirationDate", ""))
    ci = [c for c in certs if "Nutrac CI" in (c["attributes"].get("name", "") + c["attributes"].get("displayName", ""))]
    victim = (ci or certs)[:1]
    if not victim:
        break
    print("entferne altes Zertifikat", victim[0]["id"])
    call("DELETE", "/v1/certificates/" + victim[0]["id"])
if not cert:
    raise SystemExit("Konnte kein Verteilungs-Zertifikat anlegen")

der = os.path.join(T, "dist.cer")
open(der, "wb").write(base64.b64decode(cert["attributes"]["certificateContent"]))
pem = os.path.join(T, "dist.pem")
sh("openssl", "x509", "-inform", "DER", "-in", der, "-out", pem)
p12 = os.path.join(T, "dist.p12")
r = subprocess.run(["openssl", "pkcs12", "-export", "-legacy", "-inkey", pk, "-in", pem, "-out", p12, "-passout", "pass:nutrac"])
if r.returncode != 0:
    sh("openssl", "pkcs12", "-export", "-inkey", pk, "-in", pem, "-out", p12, "-passout", "pass:nutrac")

kc = os.path.join(T, "ci.keychain-db")
sh("security", "create-keychain", "-p", "nutrac", kc)
sh("security", "set-keychain-settings", "-lut", "21600", kc)
sh("security", "unlock-keychain", "-p", "nutrac", kc)
sh("security", "import", p12, "-k", kc, "-P", "nutrac", "-T", "/usr/bin/codesign", "-T", "/usr/bin/security")
sh("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", "nutrac", kc)
existing = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout.split()
sh("security", "list-keychains", "-d", "user", "-s", kc, *[x.strip('"') for x in existing])
print("Zertifikat installiert")

# 2) Profile
dirs = [os.path.expanduser("~/Library/MobileDevice/Provisioning Profiles"),
        os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")]
for d in dirs:
    os.makedirs(d, exist_ok=True)

names = {}
for ident, label in [("de.benvoemel.nutrac", "App"), ("de.benvoemel.nutrac.widget", "Widget")]:
    st, j = call("GET", "/v1/bundleIds?filter[identifier]=" + ident)
    bid = next(x["id"] for x in j["data"] if x["attributes"]["identifier"] == ident)
    name = "Nutrac CI " + label
    st, j = call("GET", "/v1/profiles?filter[name]=" + urllib.parse.quote(name) + "&limit=20")
    for p in j.get("data", []):
        call("DELETE", "/v1/profiles/" + p["id"])
    st, j = call("POST", "/v1/profiles", {"data": {"type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
                          "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]}}}})
    if st not in (200, 201):
        raise SystemExit("Profil " + ident + ": " + str(st) + " " + json.dumps(j)[:500])
    content = base64.b64decode(j["data"]["attributes"]["profileContent"])
    uuid = j["data"]["attributes"]["uuid"]
    for d in dirs:
        open(os.path.join(d, uuid + ".mobileprovision"), "wb").write(content)
    names[ident] = name
    print("Profil installiert:", name)

with open(os.environ["GITHUB_ENV"], "a") as f:
    f.write("PROFILE_APP=" + names["de.benvoemel.nutrac"] + "\n")
    f.write("PROFILE_WIDGET=" + names["de.benvoemel.nutrac.widget"] + "\n")
