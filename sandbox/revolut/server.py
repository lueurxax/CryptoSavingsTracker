"""HTTPS transport and owner console for the internal simulator. It has no bank endpoint."""
import argparse
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
from pathlib import Path
import secrets
import socket
import ssl
import sys
import time

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

from . import identity
from .authority import Authority, DomainError
from .fixture_signing import FixtureSigning
from .provider import FakeProvider
from .storage import Store, private_material

PROTOCOL = "1"
MAX_BODY = 256 * 1024


def endpoint_host(value):
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        if value == "localhost":
            return value
        raise ValueError("Bind to localhost or a specific, private LAN IP address.") from None
    if address.is_unspecified or address.is_multicast or not (address.is_loopback or address.is_private):
        raise ValueError("Bind to localhost or a specific, private LAN IP address.")
    return str(address)


def tls_identity(directory, host):
    def create():
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "CryptoSavingsTracker sandbox")])
        now = datetime.now(timezone.utc)
        addresses = {ipaddress.ip_address("127.0.0.1"), ipaddress.ip_address("::1")}
        if host != "localhost":
            addresses.add(ipaddress.ip_address(host))
        names = [x509.DNSName("localhost"), *[x509.IPAddress(ip) for ip in addresses]]
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
                .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
                .not_valid_after(now + timedelta(days=365))
                .add_extension(x509.SubjectAlternativeName(names), critical=False)
                .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
                .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
                .add_extension(x509.KeyUsage(digital_signature=True, content_commitment=False,
                                             key_encipherment=False, data_encipherment=False,
                                             key_agreement=False, key_cert_sign=False, crl_sign=False,
                                             encipher_only=None, decipher_only=None), critical=True)
                .sign(key, hashes.SHA256()))
        return (cert.public_bytes(serialization.Encoding.PEM)
                + key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                    serialization.NoEncryption()))
    path = directory / "transport.pem"
    data = private_material(path, create)
    certificate = x509.load_pem_x509_certificate(data)
    return path, certificate.fingerprint(hashes.SHA256()).hex()


def unique_fields(pairs):
    values = {}
    for key, value in pairs:
        if key in values:
            raise ValueError("Duplicate field")
        values[key] = value
    return values


class Handler(BaseHTTPRequestHandler):
    server_version = "CST-Sandbox"
    sys_version = ""

    def log_message(self, format, *args):
        # BaseHTTPRequestHandler otherwise writes paths and caller-supplied text to stderr.
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def reply(self, status, data):
        encoded = json.dumps(data, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(encoded)))
        self.end_headers()
        self.wfile.write(encoded)

    def do_POST(self):
        started = time.monotonic()
        correlation = secrets.token_hex(6)
        status = 500
        try:
            if self.path not in ("/v1/pair", "/v1/command"):
                raise identity.AccessError("unknown_route", 404)
            if self.headers.get("X-Pilot-Protocol") != PROTOCOL:
                raise identity.AccessError("protocol_unsupported", 426)
            if self.headers.get_content_type() != "application/json":
                raise identity.AccessError("json_required", 415)
            try:
                size = int(self.headers.get("Content-Length", ""))
            except ValueError:
                raise identity.AccessError("length_required", 411) from None
            if not 0 < size <= MAX_BODY or self.headers.get("Transfer-Encoding"):
                raise identity.AccessError("invalid_size", 413)
            caller = None
            if self.path == "/v1/command":
                caller = identity.principal(self.server.store, self.headers.get("Authorization"))
            try:
                body = json.loads(self.rfile.read(size), object_pairs_hook=unique_fields)
                if not isinstance(body, dict):
                    raise ValueError("Object required")
            except (ValueError, UnicodeDecodeError, RecursionError):
                raise identity.AccessError("invalid_request", 400) from None
            if caller is None:
                result = identity.pair(self.server.store, body.get("code"), body.get("deviceID"))
            elif body.get("op") == "handoff":
                result = identity.handoff(self.server.store, caller, body)
            else:
                body.pop("psuHeaders", None)
                if body.get("op") in ("preview", "renew", "refresh", "save", "restore", "reselect"):
                    headers = {"PSU-IP-Address": self.client_address[0]}
                    if agent := self.headers.get("User-Agent"):
                        headers["PSU-User-Agent"] = agent
                    if language := self.headers.get("Accept-Language"):
                        headers["PSU-Accept-Language"] = language
                    body["psuHeaders"] = headers
                result = self.server.authority.command(caller, body)
            status = 200
        except identity.AccessError as error:
            status, result = error.status, {"error": error.code}
        except DomainError as error:
            status, result = 409, {"error": error.code}
        except (ValueError, TypeError, OverflowError):
            status, result = 400, {"error": "invalid_request"}
        except Exception:
            status, result = 500, {"error": "service_unavailable"}
        if self.server.diagnostics:
            elapsed = round((time.monotonic() - started) * 1000)
            print(f"rpc status={status} elapsed_ms={elapsed} correlation={correlation}", file=sys.stderr, flush=True)
        self.reply(status, result)


class PilotServer(ThreadingHTTPServer):
    daemon_threads = True

    def finish_request(self, request, client_address):
        # ThreadingHTTPServer dispatches the raw accepted socket to this worker.
        request.settimeout(5)
        with self.tls_context.wrap_socket(request, server_side=True) as connection:
            try:
                super().finish_request(connection, client_address)
            finally:
                # The thread's outer shutdown now owns only a detached raw socket.
                self.shutdown_request(connection)

    def handle_error(self, request, client_address):
        if self.diagnostics:
            print("rpc response_unavailable", file=sys.stderr, flush=True)


def make_server(store, host, port, diagnostics=False):
    host = endpoint_host(host)
    path, pin = tls_identity(store.directory, host)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    tls.load_cert_chain(path)
    # Bind IPv6 explicitly when the owner selected an IPv6 interface.
    server_type = PilotServer
    if ":" in host:
        class IPv6PilotServer(PilotServer):
            address_family = socket.AF_INET6
        server_type = IPv6PilotServer
    server = server_type((host, port), Handler)
    server.store = store
    server.diagnostics = diagnostics
    server.authority = Authority(store, FakeProvider(store=store, signing=FixtureSigning(store)))
    server.authority.retry_cleanup()
    server.tls_context = tls
    return server, pin


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, default=Path.home() / "Library/Application Support/CSTRevolutSandboxOwner")
    sub = parser.add_subparsers(dest="command", required=True)
    serve = sub.add_parser("serve")
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8765)
    serve.add_argument("--diagnostics", action="store_true")
    pair_code = sub.add_parser("pair-code")
    pair_code.add_argument("role", choices=("writer", "viewer"))
    sub.add_parser("devices")
    handoff = sub.add_parser("recover-writer")
    handoff.add_argument("device_id")
    revoke = sub.add_parser("revoke-device")
    revoke.add_argument("device_id")
    flag = sub.add_parser("feature")
    flag.add_argument("setting", choices=("on", "off"))
    opening_file = sub.add_parser("install-opening", help="Register an independently frozen, complete manual source")
    opening_file.add_argument("file", type=Path)
    opening_file.add_argument("--expected-revision", type=int, required=True)
    balance = sub.add_parser("balance")
    balance.add_argument("currency", choices=("EUR", "GBP"))
    balance.add_argument("minor", type=int, help="Signed integer cents or pence for the fake holding")
    balance.add_argument("--basis", choices=("ITAV", "CLBD"), default="ITAV")
    balance.add_argument("--uncertain-credit", action="store_true")
    missing = sub.add_parser("omit-balance")
    missing.add_argument("currency", choices=("EUR", "GBP"))
    args = parser.parse_args()
    store = Store(args.state_dir)
    if args.command == "serve":
        server, pin = make_server(store, args.host, args.port, args.diagnostics)
        url_host = f"[{args.host}]" if ":" in args.host else args.host
        print(f"Sandbox URL https://{url_host}:{server.server_port}\nCertificate SHA-256 {pin}", flush=True)
        with server:
            server.serve_forever()
    elif args.command == "install-opening":
        from .ledger import ledger
        from .opening import install
        with store.transaction() as state:
            revision = install(ledger(state), json.loads(args.file.read_text()), args.expected_revision)
        print(f"Opening inventory revision {revision}")
    elif args.command == "pair-code":
        print(identity.invite(store, args.role), flush=True)
    elif args.command == "devices":
        with store.transaction() as state:
            print(json.dumps([{"deviceID": k, "role": d["role"]} for k, d in state["devices"].items()]))
    elif args.command == "recover-writer":
        with store.transaction() as state:
            identity.transfer(state, identity.identifier(args.device_id))
    elif args.command == "revoke-device":
        identity.revoke_device(store, args.device_id)
    elif args.command == "feature":
        identity.enable(store, args.setting == "on")
    elif args.command in ("balance", "omit-balance"):
        rows = [] if args.command == "omit-balance" else [
            {"currency": args.currency, "minor": str(args.minor), "basis": args.basis, "ownFunds": not args.uncertain_credit}
        ]
        FakeProvider(store=store).set_balances(args.currency, rows)


if __name__ == "__main__":
    try:
        main()
    except (identity.AccessError, DomainError, ValueError, OSError) as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
