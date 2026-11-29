"""Atomic encrypted storage for the single-owner simulator."""
import contextlib
import json
import os
from pathlib import Path
import secrets
import sqlite3
import stat
import tempfile

from cryptography.hazmat.primitives.ciphers.aead import AESGCM


def private_directory(path):
    directory = Path(path).expanduser()
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    info = directory.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError("Use an owner-only sandbox directory (mode 0700).")
    return directory


def private_material(path, generate, *, may_create=True):
    """Publish complete bytes atomically, including when two owner commands start together."""
    if not path.exists():
        if not may_create:
            raise ValueError("The existing sandbox ledger requires its original encryption key.")
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".new-", delete=False) as tmp:
            temporary = Path(tmp.name)
            try:
                tmp.write(generate())
                tmp.flush()
                os.fsync(tmp.fileno())
                try:
                    os.link(temporary, path)
                except FileExistsError:
                    pass
            finally:
                temporary.unlink(missing_ok=True)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as reader:
        info = os.fstat(reader.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ValueError("Sandbox private material must be an owner-only regular file.")
        return reader.read()


def initial_state():
    return {
        "devices": {}, "writer": None, "epoch": 0, "enabled": True,
        "flagRevision": 0, "recoveryRequired": None, "pairing": {}, "adminReceipts": {},
    }


class Store:
    associated_data = b"CST Revolut simulated owner ledger v1"

    def __init__(self, directory):
        self.directory = private_directory(directory)
        self.path = self.directory / "ledger.sqlite3"
        key = private_material(
            self.directory / "ledger.key", lambda: AESGCM.generate_key(bit_length=256),
            may_create=not self.path.exists(),
        )
        self.cipher = AESGCM(key)
        fd = os.open(self.path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        os.close(fd)
        with contextlib.closing(self._connect()) as db:
            db.execute("CREATE TABLE IF NOT EXISTS owner_state (id INTEGER PRIMARY KEY CHECK (id=1), payload BLOB NOT NULL)")
        with self.transaction():
            pass

    def _connect(self):
        db = sqlite3.connect(self.path, timeout=12, isolation_level=None)
        db.execute("PRAGMA secure_delete=ON")
        db.execute("PRAGMA synchronous=FULL")
        return db

    @contextlib.contextmanager
    def transaction(self):
        with contextlib.closing(self._connect()) as db:
            db.execute("BEGIN IMMEDIATE")
            try:
                row = db.execute("SELECT payload FROM owner_state WHERE id=1").fetchone()
                original = None
                if row is None:
                    state = initial_state()
                else:
                    record = row[0]
                    original = self.cipher.decrypt(record[:12], record[12:], self.associated_data)
                    state = json.loads(original)
                yield state
                encoded = json.dumps(state, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False).encode()
                if encoded != original:
                    nonce = secrets.token_bytes(12)
                    record = nonce + self.cipher.encrypt(nonce, encoded, self.associated_data)
                    db.execute("INSERT OR REPLACE INTO owner_state(id,payload) VALUES(1,?)", (record,))
                db.commit()
            except BaseException:
                db.rollback()
                raise
