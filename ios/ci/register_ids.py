"""Legt die App-IDs (App + Widget) bei Apple an, falls es sie noch nicht gibt."""
import json, os, time, urllib.request, urllib.error
import jwt

key = os.environ["ASC_KEY_P8"].strip()
token = jwt.encode(
    {"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": int(time.time()), "exp": int(time.time()) + 900, "aud": "appstoreconnect-v1"},
    key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"].strip(), "typ": "JWT"})

def call(method, path, body=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")

for ident, name in [("de.benvoemel.nutrac", "Nutrac"), ("de.benvoemel.nutrac.widget", "Nutrac Widget")]:
    st, j = call("GET", "/v1/bundleIds?filter[identifier]=" + ident)
    if st == 200 and any(x["attributes"]["identifier"] == ident for x in j.get("data", [])):
        print("vorhanden:", ident)
        continue
    st, j = call("POST", "/v1/bundleIds", {"data": {"type": "bundleIds", "attributes": {"identifier": ident, "name": name, "platform": "IOS"}}})
    print("angelegt:" if st in (200, 201) else "Fehler:", ident, st, "" if st in (200, 201) else j)
    if st == 401:
        raise SystemExit("Apple-Schlüssel stimmt nicht (ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_P8 prüfen)")

st, j = call("GET", "/v1/apps?filter[bundleId]=de.benvoemel.nutrac")
if st == 200 and not j.get("data"):
    print("::warning::Es gibt noch keine App 'Nutrac' in App Store Connect. Bitte dort anlegen (Meine Apps → + → Neue App, Bundle-ID de.benvoemel.nutrac) und den Lauf wiederholen.")
else:
    print("App in App Store Connect gefunden.")

# Schlüsseldatei sauber für Xcode schreiben (Zeilenumbrüche können beim Kopieren verloren gehen)
import re, textwrap
body = re.sub(r"-----[^-]+-----", "", key)
body = re.sub(r"\s+", "", body)
pem = "-----BEGIN PRIVATE KEY-----\n" + "\n".join(textwrap.wrap(body, 64)) + "\n-----END PRIVATE KEY-----\n"
out = os.path.join(os.environ.get("RUNNER_TEMP", "."), "AuthKey_" + os.environ["ASC_KEY_ID"].strip() + ".p8")
open(out, "w").write(pem)
print("Schlüsseldatei geschrieben, Zeilen:", pem.count("\n"), "| im Secret:", key.count("\n") + 1)

st, j = call("GET", "/v1/certificates?limit=5")
print("Zugriff Zertifikate:", st)
st, j = call("GET", "/v1/profiles?limit=5")
print("Zugriff Profile:", st)
if st == 403:
    print("::warning::Der API-Schlüssel hat zu wenig Rechte. Er braucht den Zugriff 'Admin'.")
