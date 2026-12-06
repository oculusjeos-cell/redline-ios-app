"""TestFlight tester setup through the App Store Connect API. Prints statuses only, never the tester's details."""
import base64, json, os, sys, time

import jwt, requests
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

API = "https://api.appstoreconnect.apple.com"
BUNDLE = "com.redline.telemetry"
key = serialization.load_pem_private_key(os.environ["ASC_KEY_P8"].encode(), password=None)
secret_words = []


def say(text):
    for word in secret_words:
        text = text.replace(word, "<tester>")
    print(text, flush=True)


def unseal(sealed):
    blob = base64.b64decode(sealed)
    size = int.from_bytes(blob[:2], "big")
    ephemeral = serialization.load_der_public_key(blob[2:2 + size])
    nonce, body = blob[2 + size:14 + size], blob[14 + size:]
    shared = key.exchange(ec.ECDH(), ephemeral)
    aes = HKDF(hashes.SHA256(), 32, None, b"redline-tester").derive(shared)
    return json.loads(AESGCM(aes).decrypt(nonce, body, None))


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


session = requests.Session()


def call(method, path, body=None, params=None):
    response = session.request(method, API + path, params=params, json=body,
                               headers={"Authorization": f"Bearer {token()}"}, timeout=60)
    data = response.json() if response.content else {}
    if response.status_code >= 300:
        details = "; ".join(f"{e.get('code')}: {e.get('detail')}" for e in data.get("errors", []))
        say(f"{method} {path.split('?')[0]} -> {response.status_code} {details}")
    return response.status_code, data


def main():
    mode = os.environ.get("MODE", "status")
    if mode == "pubkey":
        print(key.public_key().public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode())
        return 0
    status, apps = call("GET", "/v1/apps", params={"filter[bundleId]": BUNDLE})
    if status >= 300 or not apps.get("data"):
        say("App not found")
        return 1
    app = apps["data"][0]["id"]
    _, groups = call("GET", f"/v1/apps/{app}/betaGroups", params={"limit": 50})
    for group in groups.get("data", []):
        a = group["attributes"]
        say(f"Group {a['name']}: internal={a.get('isInternalGroup')} publicLink={a.get('publicLinkEnabled')}")
    if mode == "status" and not os.environ.get("SEALED"):
        # Counts and roles only: no names or emails.
        _, invites = call("GET", "/v1/userInvitations", params={"limit": 50})
        for invite in invites.get("data", []):
            a = invite["attributes"]
            say(f"Pending team invitation: roles={a.get('roles')} allApps={a.get('allAppsVisible')} expires={a.get('expirationDate')}")
        say(f"Pending team invitations: {len(invites.get('data', []))}")
        for group in groups.get("data", []):
            _, members = call("GET", f"/v1/betaGroups/{group['id']}/betaTesters", params={"limit": 200})
            states = [m["attributes"].get("state") for m in members.get("data", [])]
            say(f"Group {group['attributes']['name']}: {len(states)} testers, states={states}")
        return 0
    tester = unseal(os.environ["SEALED"])
    email, first, last = tester["email"], tester.get("first", ""), tester.get("last", "")
    secret_words.extend([w for w in (email, first, last) if w])
    for word in secret_words:
        print(f"::add-mask::{word}")

    _, testers = call("GET", "/v1/betaTesters", params={"filter[email]": email, "include": "betaGroups"})
    if testers.get("data"):
        names = [g["attributes"]["name"] for g in testers.get("included", []) if g["type"] == "betaGroups"]
        say(f"Tester exists, state={testers['data'][0]['attributes'].get('state')}, groups={names}")
    _, users = call("GET", "/v1/users", params={"filter[username]": email})
    user = (users.get("data") or [None])[0]
    _, invites = call("GET", "/v1/userInvitations", params={"filter[email]": email})
    say(f"Team user: {'yes' if user else 'no'}, pending invitation: {'yes' if invites.get('data') else 'no'}")
    if mode == "status":
        return 0

    internal = next((g for g in groups.get("data", []) if g["attributes"].get("isInternalGroup")), None)
    if user:
        if not internal:
            status, made = call("POST", "/v1/betaGroups", {"data": {"type": "betaGroups", "attributes": {
                "name": "Family", "isInternalGroup": True, "hasAccessToAllBuilds": True},
                "relationships": {"app": {"data": {"type": "apps", "id": app}}}}})
            if status >= 300:
                return 1
            internal = made["data"]
        status, _ = call("POST", "/v1/betaTesters", {"data": {"type": "betaTesters", "attributes": {
            "email": email, "firstName": first, "lastName": last},
            "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": internal["id"]}]}}}})
        say("Added to internal testers" if status < 300 else "Could not add to internal testers")
        return 0 if status < 300 else 1
    if invites.get("data"):
        say("Invitation already sent; run invite again after it is accepted to add the internal tester")
        return 0
    status, _ = call("POST", "/v1/userInvitations", {"data": {"type": "userInvitations", "attributes": {
        "email": email, "firstName": first, "lastName": last, "roles": ["MARKETING"],
        "allAppsVisible": False, "provisioningAllowed": False},
        "relationships": {"visibleApps": {"data": [{"type": "apps", "id": app}]}}}})
    if status < 300:
        say("Team invitation sent (Marketing role, Redline only); run invite again after it is accepted")
        return 0
    say("Team invitation refused; the API key likely lacks the Admin role")
    return 2


sys.exit(main())
