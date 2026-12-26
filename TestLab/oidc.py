"""Loopback-only test identity provider for the disposable Vault lab.

Run via oidc.sh. The sole identity is a synthetic lab user. The browser
redirect is fixed and only the lab Vault client can exchange a code.
"""
import base64
import hashlib
import json
import secrets
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qsl, urlencode, urlsplit

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

ISSUER = "http://host.docker.internal:8897"
REDIRECT = "http://localhost:8250/oidc/callback"
KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
PUBLIC = KEY.public_key().public_numbers()
codes = {}


def encode(data):
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def number(n):
    return encode(n.to_bytes((n.bit_length() + 7) // 8, "big"))


def signed_identity(nonce):
    now = int(time.time())
    header = {"alg": "RS256", "kid": "lab"}
    claims = {"iss": ISSUER, "aud": "termstead", "sub": "lab-user",
              "nonce": nonce, "iat": now, "exp": now + 120}
    body = ".".join(encode(json.dumps(part).encode()) for part in (header, claims))
    signature = KEY.sign(body.encode(), padding.PKCS1v15(), hashes.SHA256())
    return body + "." + encode(signature)


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass  # The URL contains the state and authorization code.

    def send_json(self, obj):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        request = urlsplit(self.path)
        query = dict(parse_qsl(request.query))
        if request.path == "/.well-known/openid-configuration":
            self.send_json(dict(issuer=ISSUER, authorization_endpoint="http://127.0.0.1:8897/auth",
                                token_endpoint=ISSUER + "/token", jwks_uri=ISSUER + "/keys",
                                response_types_supported=["code"], subject_types_supported=["public"],
                                id_token_signing_alg_values_supported=["RS256"]))
        elif request.path == "/keys":
            self.send_json(dict(keys=[dict(kty="RSA", kid="lab", use="sig", alg="RS256",
                                           n=number(PUBLIC.n), e=number(PUBLIC.e))]))
        elif request.path == "/auth" and query.get("redirect_uri") == REDIRECT and query.get("client_id") == "termstead":
            if not all(query.get(k) for k in ("nonce", "state", "code_challenge")):
                return self.send_error(400)
            code = secrets.token_urlsafe(24)
            codes[code] = (time.monotonic() + 60, query)
            self.send_response(302)
            self.send_header("Location", REDIRECT + "?" + urlencode(dict(code=code, state=query["state"])))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path != "/token":
            return self.send_error(404)
        length = int(self.headers.get("Content-Length", 0))
        if not 0 < length < 8192:
            return self.send_error(400)
        data = dict(parse_qsl(self.rfile.read(length).decode()))
        expires, query = codes.pop(data.get("code"), (0, {}))
        challenge = encode(hashlib.sha256(data.get("code_verifier", "").encode()).digest())
        if (time.monotonic() >= expires or data.get("redirect_uri") != REDIRECT
                or challenge != query.get("code_challenge")):
            return self.send_error(400)
        self.send_json(dict(access_token=secrets.token_urlsafe(32), id_token=signed_identity(query["nonce"]),
                            token_type="Bearer", expires_in=120))


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8897), Provider).serve_forever()
