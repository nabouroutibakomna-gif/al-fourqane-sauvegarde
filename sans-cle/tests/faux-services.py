"""Faux GitHub (preuves d'identité signées, dépôt privé, releases) et faux stockage Supabase. Données inventées."""
import base64, hashlib, json, os, re, sys, time, urllib.parse, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from cryptography.hazmat.primitives.asymmetric import rsa
import jwt

PORT, STOCK = int(sys.argv[1]), sys.argv[2]
CLE, PIRATE = (rsa.generate_private_key(public_exponent=65537, key_size=2048) for _ in range(2))
b = lambda n: base64.urlsafe_b64encode(n.to_bytes((n.bit_length() + 7) // 8, "big")).rstrip(b"=").decode()
E = {"prive": True, "release": None, "pieces": {}, "abimer": False, "n": 0}
H = f"http://127.0.0.1:{PORT}"

def preuve(aud, change=None, cle=CLE):
    t = int(time.time())
    c = {"iss": H, "aud": aud, "iat": t, "nbf": t - 5, "exp": t + 300, "jti": str(uuid.uuid4()), "repository_id": "1403100232",
         "repository_owner_id": "286657504", "repository_visibility": "private", "ref": "refs/heads/main", "event_name": "schedule",
         "workflow_ref": "nabouroutibakomna-gif/al-fourqane-/.github/workflows/sauvegarde-nuit.yml@refs/heads/main",
         "runner_environment": "github-hosted", "run_id": "1", "run_attempt": "1"}
    c.update(change or {})
    return jwt.encode(c, cle, algorithm="RS256", headers={"kid": "k1"})

class S(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def rep(self, corps, code=200, brut=False):
        d = corps if brut else json.dumps(corps).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(d))); self.end_headers(); self.wfile.write(d)
    def corps(self): return self.rfile.read(int(self.headers.get("Content-Length") or 0))
    def vue(self, i, a): return {"id": i, "name": a["n"], "state": "uploaded", "url": f"{H}/repos/x/y/releases/assets/{i}"}
    def do_GET(self):
        u = urllib.parse.urlsplit(self.path); q = dict(urllib.parse.parse_qsl(u.query)); p = u.path
        if p == "/jwks": n = CLE.public_key().public_numbers(); return self.rep({"keys": [{"kid": "k1", "kty": "RSA", "alg": "RS256", "n": b(n.n), "e": b(n.e)}]})
        if p == "/oidc": return self.rep({"value": preuve(q["audience"])}) if self.headers["Authorization"] == "Bearer demande" else self.rep({}, 403)
        if p == "/faux-jeton": return self.rep({"value": preuve(q.get("aud", "sauvegarde-al-fourqane"), json.loads(q.get("c", "{}")), PIRATE if q.get("pirate") else CLE)})
        if p == "/regler": E.update(json.loads(q["e"])); return self.rep({})
        if p == "/etat": return self.rep({"noms": sorted(a["n"] for a in E["pieces"].values())})
        if p.startswith("/contenu/"): return self.rep(next(a["c"] for a in E["pieces"].values() if a["n"] == p[9:]), brut=True)
        if p.startswith("/storage/v1/lien/"):
            f = os.path.join(STOCK, bytes.fromhex(p[17:]).decode()); return self.rep(open(f, "rb").read(), brut=True)
        if p.startswith("/objet/"):  # comme GitHub : autre serveur, refuse le jeton
            if self.headers.get("Authorization"): return self.rep({}, 400)
            c = E["pieces"][int(p[7:])]["c"]; return self.rep((b"X" + c[1:]) if E["abimer"] else c, brut=True)
        if self.headers.get("Authorization") != "Bearer jeton-github": return self.rep({}, 401)
        if p == "/repos/x/y": return self.rep({"private": E["prive"]})
        if p == "/repos/x/y/releases/tags/sauvegardes": return self.rep(E["release"]) if E["release"] else self.rep({}, 404)
        if p == "/repos/x/y/releases/7/assets":
            l = [self.vue(i, a) for i, a in E["pieces"].items()]; k = int(q["page"]) - 1; return self.rep(l[k * 100:k * 100 + 100])
        m = re.match(r"/repos/x/y/releases/assets/(\d+)$", p)
        if m: self.send_response(302); self.send_header("Location", f"http://localhost:{PORT}/objet/{m[1]}"); self.send_header("Content-Length", "0"); self.end_headers(); return
        self.rep({}, 404)
    def do_POST(self):
        u = urllib.parse.urlsplit(self.path); d = self.corps()
        if u.path.startswith("/storage/v1/object/sign/"):
            if self.headers["Authorization"] != "Bearer cle-service": return self.rep({}, 403)
            s = u.path.split("/")[-1]; r = []
            for c in json.loads(d)["paths"]:
                ok = os.path.exists(os.path.join(STOCK, s, c)); r.append({"path": c, "signedURL": "/lien/" + f"{s}/{c}".encode().hex() if ok else None, "error": None if ok else "x"})
            return self.rep(r)
        if self.headers.get("Authorization") != "Bearer jeton-github": return self.rep({}, 401)
        if u.path == "/repos/x/y/releases": E["release"] = {"id": 7, "upload_url": f"{H}/envoi{{?name,label}}"}; return self.rep(E["release"], 201)
        if u.path == "/envoi": E["n"] += 1; E["pieces"][E["n"]] = {"n": dict(urllib.parse.parse_qsl(u.query))["name"], "c": d}; return self.rep(self.vue(E["n"], E["pieces"][E["n"]]), 201)
        self.rep({}, 404)
    def do_DELETE(self): del E["pieces"][int(self.path.split("/")[-1])]; self.send_response(204); self.end_headers()
ThreadingHTTPServer(("127.0.0.1", PORT), S).serve_forever()
