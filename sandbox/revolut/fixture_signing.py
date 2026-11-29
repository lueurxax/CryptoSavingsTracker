"""Request authentication between the owner service and its in-process fake provider."""
import base64
import json
import time

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

from .storage import private_material


def segment(value):
    data = json.dumps(value, sort_keys=True, separators=(",", ":")).encode()
    return base64.urlsafe_b64encode(data).rstrip(b"=")


class FixtureSigningError(Exception):
    pass


class FixtureSigning:
    header = segment({"alg": "RS256", "typ": "JWT", "kid": "revolut-local-fixture"})
    audience = "urn:cst:simulated-provider"

    def __init__(self, store):
        self.store = store

    @staticmethod
    def generate_key():
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        return key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                 serialization.NoEncryption())

    def authenticate(self, action):
        # The simulated provider pins its verifier on first use. Losing/changing
        # the owner's signer must never re-register a key or invalidate paired devices.
        try:
            with self.store.transaction() as state:
                verifier = state.get("fixtureProviderVerificationKey")
                raw = private_material(self.store.directory / "fixture-provider.key", self.generate_key,
                                       may_create=verifier is None)
                key = serialization.load_pem_private_key(raw, password=None)
                if not isinstance(key, rsa.RSAPrivateKey) or key.key_size < 2048:
                    raise ValueError("Invalid local fixture signer")
                if verifier is None:
                    public = key.public_key().public_bytes(serialization.Encoding.PEM,
                                                           serialization.PublicFormat.SubjectPublicKeyInfo)
                    verifier = state["fixtureProviderVerificationKey"] = public.decode("ascii")
            issued = int(time.time())
            claims = {"iss": "cst-owner-simulator", "aud": self.audience, "iat": issued, "exp": issued + 60,
                      "action": action}
            signed = self.header + b"." + segment(claims)
            signature = key.sign(signed, padding.PKCS1v15(), hashes.SHA256())
            self.verify(verifier, action, signed, signature, issued)
        except (InvalidSignature, OSError, ValueError, TypeError) as error:
            raise FixtureSigningError from error

    @classmethod
    def verify(cls, public_pem, action, signed, signature, now):
        public = serialization.load_pem_public_key(public_pem.encode("ascii"))
        if not isinstance(public, rsa.RSAPublicKey):
            raise ValueError("Invalid fixture verifier")
        public.verify(signature, signed, padding.PKCS1v15(), hashes.SHA256())
        header, payload = signed.split(b".")
        claims = json.loads(base64.urlsafe_b64decode(payload + b"=" * (-len(payload) % 4)))
        if (header != cls.header or claims.get("iss") != "cst-owner-simulator" or
                claims.get("aud") != cls.audience or claims.get("action") != action or
                not claims["iat"] <= now < claims["exp"] <= claims["iat"] + 60):
            raise ValueError("Invalid fixture assertion")
