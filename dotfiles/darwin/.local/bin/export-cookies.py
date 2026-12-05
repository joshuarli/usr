#!/usr/bin/env python3
"""Export cookies from Helium or Safari in Netscape format."""

import ctypes
import hashlib
import json
import os
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile

MAC_EPOCH_DELTA = 978307200  # seconds between Mac (2001-01-01) and Unix (1970-01-01) epochs


def mac_abs_to_unix(t):
    return t + MAC_EPOCH_DELTA if t else 0


def parse_binary_cookies(path):
    """Yield Netscape-format rows from Safari's binary cookie file."""
    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 8 or data[:4] != b"cook":
        return

    num_pages = struct.unpack(">I", data[4:8])[0]
    page_sizes_end = 8 + num_pages * 4
    if page_sizes_end > len(data):
        return
    page_sizes = struct.unpack(">" + "I" * num_pages, data[8:page_sizes_end])
    pos = page_sizes_end

    for page_size in page_sizes:
        page_start = pos
        page_end = pos + page_size
        if page_size < 8 or page_end > len(data):
            break
        num_cookies = struct.unpack("<I", data[pos + 4 : pos + 8])[0]

        offsets = []
        for i in range(num_cookies):
            off = pos + 8 + i * 4
            if off + 4 > page_end:
                break
            offsets.append(struct.unpack("<I", data[off : off + 4])[0])

        for co in offsets:
            cs = page_start + co
            if cs + 48 > page_end:
                continue
            record_size = struct.unpack("<I", data[cs : cs + 4])[0]
            if record_size < 48 or cs + record_size > page_end:
                continue

            def read_str(offset, cs=cs, record_size=record_size):
                at = cs + offset
                if offset < 0 or at >= cs + record_size:
                    return ""
                end = data.find(b"\x00", at, cs + record_size)
                return data[at:end].decode("utf-8", errors="replace") if end != -1 else ""

            flags = struct.unpack("<I", data[cs + 8 : cs + 12])[0]
            domain_off, name_off, path_off, value_off = struct.unpack(
                "<iiii", data[cs + 16 : cs + 32]
            )
            expiry_raw = struct.unpack("<d", data[cs + 32 : cs + 40])[0]
            domain = read_str(domain_off)
            name = read_str(name_off)
            path = read_str(path_off)
            value = read_str(value_off)
            secure = "TRUE" if flags & 1 else "FALSE"
            expires = mac_abs_to_unix(int(expiry_raw)) if expiry_raw else 0
            yield (domain, "TRUE", path, secure, expires, name, value)

        pos = page_end


SAFARI_PATHS = [
    os.path.expanduser(
        "~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"
    ),
    os.path.expanduser("~/Library/Cookies/Cookies.binarycookies"),
]

CHROME_BASE = os.path.expanduser("~/Library/Application Support/net.imput.helium")
HELIUM_STORAGE_SERVICE = "Helium Storage Key"
HELIUM_STORAGE_ACCOUNT = "Helium"
_HELIUM_ENCRYPTION_KEY = None


def chrome_encryption_key():
    """Return Helium's Chromium cookie-encryption key derived from Keychain."""
    global _HELIUM_ENCRYPTION_KEY
    if _HELIUM_ENCRYPTION_KEY is not None:
        return _HELIUM_ENCRYPTION_KEY

    try:
        result = subprocess.run(
            [
                "security",
                "find-generic-password",
                "-s",
                HELIUM_STORAGE_SERVICE,
                "-a",
                HELIUM_STORAGE_ACCOUNT,
                "-w",
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(
            "timed out reading Helium Storage Key from Keychain; "
            "allow Terminal when macOS asks"
        ) from error
    except (OSError, subprocess.CalledProcessError) as error:
        raise RuntimeError(
            "could not read Helium Storage Key from Keychain; "
            "allow Terminal when macOS asks"
        ) from error

    secret = result.stdout.rstrip("\n").encode()
    if not secret:
        raise RuntimeError("Helium Storage Key entry is empty")
    _HELIUM_ENCRYPTION_KEY = hashlib.pbkdf2_hmac(
        "sha1", secret, b"saltysalt", 1003, 16
    )
    return _HELIUM_ENCRYPTION_KEY


def aes_128_cbc_decrypt(key: bytes, iv: bytes, ciphertext: bytes) -> bytes:
    """Decrypt PKCS#7-padded AES-128-CBC with macOS CommonCrypto."""
    k_cc_decrypt, k_cc_algorithm_aes, k_cc_option_pkcs7_padding = 1, 0, 1
    k_cc_success = 0
    if len(key) != 16 or len(iv) != 16 or not ciphertext or len(ciphertext) % 16:
        raise ValueError("invalid AES-128-CBC input")
    cc_crypt = ctypes.CDLL("/usr/lib/libSystem.B.dylib").CCCrypt
    cc_crypt.restype = ctypes.c_int32
    cc_crypt.argtypes = [
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.c_char_p,
        ctypes.c_size_t,
        ctypes.c_char_p,
        ctypes.c_char_p,
        ctypes.c_size_t,
        ctypes.c_char_p,
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    out = ctypes.create_string_buffer(len(ciphertext))
    moved = ctypes.c_size_t(0)
    status = cc_crypt(
        k_cc_decrypt,
        k_cc_algorithm_aes,
        k_cc_option_pkcs7_padding,
        key,
        len(key),
        iv,
        ciphertext,
        len(ciphertext),
        out,
        len(out),
        ctypes.byref(moved),
    )
    if status != k_cc_success:
        raise ValueError("could not decrypt Chromium cookie value")
    return out.raw[: moved.value]


def decrypt_chrome_value(encrypted_value, key, host_key=None):
    """Decrypt a macOS Chromium v10/v11 cookie value."""
    if not encrypted_value:
        return ""
    if not encrypted_value.startswith((b"v10", b"v11")):
        raise ValueError("unsupported Chromium cookie encryption format")

    plaintext = aes_128_cbc_decrypt(key, b" " * 16, encrypted_value[3:])
    if host_key is not None:
        host_hash = hashlib.sha256(host_key.encode()).digest()
        if plaintext.startswith(host_hash):
            plaintext = plaintext[len(host_hash) :]
    return plaintext.decode("utf-8")


def find_chrome_cookies():
    state_path = os.path.join(CHROME_BASE, "Local State")
    profile = "Default"
    try:
        with open(state_path) as f:
            state = json.load(f)
            profile = state.get("profile", {}).get("last_used", "Default")
    except (FileNotFoundError, json.JSONDecodeError):
        pass
    db = os.path.join(CHROME_BASE, profile, "Cookies")
    if not os.path.isfile(db):
        print(f"Chrome cookies DB not found: {db}", file=sys.stderr)
        return None
    return db


def find_safari_cookies():
    for p in SAFARI_PATHS:
        if os.path.isfile(p):
            return p
    print("Safari cookies file not found", file=sys.stderr)
    return None


def query_chrome(db_path, hostnames):
    tmp = tempfile.NamedTemporaryFile(delete=False, suffix=".cookies")
    try:
        shutil.copy2(db_path, tmp.name)
        tmp.close()
        con = sqlite3.connect(tmp.name)
        conditions = []
        params = []
        for hostname in hostnames:
            conditions.append("(lower(host_key) = ? OR lower(host_key) LIKE ?)")
            params.extend((hostname, f"%.{hostname}"))
        rows = con.execute(
            f"""SELECT host_key, 'TRUE', path,
                      CASE WHEN is_secure THEN 'TRUE' ELSE 'FALSE' END,
                      CASE WHEN expires_utc = 0 THEN 0
                           ELSE CAST(expires_utc / 1000000 - 11644473600 AS INTEGER)
                       END,
                      name, value, encrypted_value
               FROM cookies
               WHERE {' OR '.join(conditions)}
               ORDER BY host_key, name""",
            params,
        ).fetchall()
        con.close()
    finally:
        os.unlink(tmp.name)

    key = None
    decrypted_rows = []
    for row in rows:
        encrypted_value = row[7]
        value = row[6]
        if not value and encrypted_value:
            if key is None:
                key = chrome_encryption_key()
            try:
                value = decrypt_chrome_value(encrypted_value, key, row[0])
            except ValueError:
                print(
                    f"Warning: skipping undecryptable Helium cookie {row[5]} "
                    f"for {row[0]}",
                    file=sys.stderr,
                )
                continue
        decrypted_rows.append((*row[:6], value))
    return decrypted_rows


def query_safari(db_path, hostnames):
    try:
        rows = list(parse_binary_cookies(db_path))
    except PermissionError:
        print("Cannot read Safari cookies — grant Full Disk Access to Terminal in"
              " System Settings > Privacy & Security > Full Disk Access", file=sys.stderr)
        return []
    return [r for r in rows if any(host_matches(r[0], h) for h in hostnames)]


def host_matches(cookie_host, hostname):
    cookie_host = cookie_host.lower().lstrip(".")
    return cookie_host == hostname or cookie_host.endswith("." + hostname)


if __name__ == "__main__":
    if len(sys.argv) == 1 or sys.argv[1] in ("-h", "--help"):
        print("""Usage: export-cookies.py BROWSER HOSTNAME [HOSTNAME ...]
Export matching browser cookies to a Netscape cookie file.
  BROWSER   Required: safari or helium.
  HOSTNAME  One or more hostnames, including subdomains in matches.
  -h, --help  Show this help.
Examples:
  export-cookies.py safari example.com
  export-cookies.py helium example.com accounts.example.com""")
        sys.exit(0)
    args = [a.lower() for a in sys.argv[1:]]
    if len(args) < 2 or args[0] not in {"safari", "helium"}:
        print("Usage: export-cookies.py [safari|helium] hostname [hostname ...]", file=sys.stderr)
        sys.exit(1)

    target, *hostnames = args
    hostname_pattern = (
        r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)*"
    )
    for hostname in hostnames:
        if not re.fullmatch(hostname_pattern, hostname):
            print(f"Invalid hostname: {hostname}", file=sys.stderr)
            sys.exit(1)

    hostnames = list(dict.fromkeys(hostnames))

    all_rows = []
    if target == "helium":
        db = find_chrome_cookies()
        if db:
            all_rows.extend(query_chrome(db, hostnames))
    else:
        db = find_safari_cookies()
        if db:
            all_rows.extend(query_safari(db, hostnames))

    if not all_rows:
        print("No cookies found", file=sys.stderr)
        sys.exit(1)

    all_rows.sort(key=lambda r: (r[0], r[5]))
    output_name = f"cookies-{hostnames[0]}.txt" if len(hostnames) == 1 else "cookies.txt"
    output_fd = os.open(output_name, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(output_fd, "w") as out:
        os.fchmod(out.fileno(), 0o600)
        out.truncate(0)
        out.write("# Netscape HTTP Cookie File\n")
        for row in all_rows:
            out.write("\t".join(str(v) for v in row) + "\n")
