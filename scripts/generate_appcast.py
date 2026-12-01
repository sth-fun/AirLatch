"""Generate a Sparkle 2 appcast.xml feed with Ed25519 signatures for AirLatch macOS DMGs."""

from __future__ import annotations

import argparse
import base64
import email.utils
import os
import pathlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape, quoteattr

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"
PKCS8_ED25519_PREFIX = bytes.fromhex("302e020100300506032b657004220420")
SPKI_ED25519_PREFIX = bytes.fromhex("302a300506032b6570032100")


def _der_to_ed25519_seed(der_bytes: bytes) -> bytes:
    if len(der_bytes) != 48 or not der_bytes.startswith(PKCS8_ED25519_PREFIX):
        raise ValueError(
            f"Expected 48-byte RFC 8410 Ed25519 PKCS#8 private key DER, got {len(der_bytes)} bytes."
        )
    return der_bytes[len(PKCS8_ED25519_PREFIX) :]


def _spki_to_ed25519_public(der_bytes: bytes) -> bytes:
    if len(der_bytes) != 44 or not der_bytes.startswith(SPKI_ED25519_PREFIX):
        raise ValueError(
            f"Expected 44-byte RFC 8410 Ed25519 SPKI public key DER, got {len(der_bytes)} bytes."
        )
    return der_bytes[len(SPKI_ED25519_PREFIX) :]


def decode_ed25519_pkcs8_der(secret_text: str) -> bytes:
    """Decode Sparkle 32-byte seed base64, 64-byte (seed||pub) base64, or PEM into PKCS#8 DER."""
    trimmed = secret_text.strip()
    if not trimmed:
        raise ValueError("Ed25519 private key input is empty.")

    if "BEGIN PRIVATE KEY" in trimmed or "BEGIN ENCRYPTED PRIVATE KEY" in trimmed:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            pem_path = tmp_dir / "key.pem"
            der_path = tmp_dir / "key.der"
            pem_path.write_text(trimmed + "\n", encoding="utf-8")
            os.chmod(pem_path, 0o600)
            subprocess.run(
                ["openssl", "pkey", "-in", str(pem_path), "-outform", "DER", "-out", str(der_path)],
                check=True,
                capture_output=True,
            )
            seed32 = _der_to_ed25519_seed(der_path.read_bytes())
            return PKCS8_ED25519_PREFIX + seed32

    try:
        raw = base64.b64decode(trimmed, validate=True)
    except Exception as exc:
        raise ValueError(f"Failed to base64-decode Ed25519 private key: {exc}") from exc

    if len(raw) == 32:
        seed32 = raw
        return PKCS8_ED25519_PREFIX + seed32
    if len(raw) == 64:
        seed32 = raw[:32]
        return PKCS8_ED25519_PREFIX + seed32
    if len(raw) == 96:
        raise ValueError(
            "Legacy 96-byte Sparkle keys are unsupported here; use a 32-byte Sparkle seed or PKCS#8 PEM key."
        )
    raise ValueError(f"Unsupported Ed25519 key byte length: {len(raw)} (expected 32, 64, or PEM).")


def sign_archive(dmg_path: pathlib.Path, secret_text: str) -> tuple[str, int, str]:
    """Sign raw DMG archive bytes using OpenSSL Ed25519 and verify against the derived public key."""
    if not dmg_path.is_file():
        raise FileNotFoundError(f"DMG file does not exist: {dmg_path}")

    pkcs8_der = decode_ed25519_pkcs8_der(secret_text)
    file_size = dmg_path.stat().st_size

    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = pathlib.Path(tmp)
        priv_der = tmp_dir / "priv.der"
        pub_der = tmp_dir / "pub.der"
        sig_path = tmp_dir / "dmg.sig"

        priv_der.write_bytes(pkcs8_der)
        os.chmod(priv_der, 0o600)

        subprocess.run(
            [
                "openssl",
                "pkey",
                "-inform",
                "DER",
                "-in",
                str(priv_der),
                "-pubout",
                "-outform",
                "DER",
                "-out",
                str(pub_der),
            ],
            check=True,
            capture_output=True,
        )

        subprocess.run(
            [
                "openssl",
                "pkeyutl",
                "-sign",
                "-rawin",
                "-keyform",
                "DER",
                "-inkey",
                str(priv_der),
                "-in",
                str(dmg_path),
                "-out",
                str(sig_path),
            ],
            check=True,
            capture_output=True,
        )

        subprocess.run(
            [
                "openssl",
                "pkeyutl",
                "-verify",
                "-rawin",
                "-pubin",
                "-keyform",
                "DER",
                "-inkey",
                str(pub_der),
                "-sigfile",
                str(sig_path),
                "-in",
                str(dmg_path),
            ],
            check=True,
            capture_output=True,
        )

        sig_bytes = sig_path.read_bytes()
        if len(sig_bytes) != 64:
            raise RuntimeError(f"Unexpected Ed25519 signature size: {len(sig_bytes)}")
        pub32 = _spki_to_ed25519_public(pub_der.read_bytes())

    sig_b64 = base64.b64encode(sig_bytes).decode("ascii")
    pub_b64 = base64.b64encode(pub32).decode("ascii")
    return sig_b64, file_size, pub_b64


def render_appcast_xml(
    *,
    version: str,
    build_number: str,
    download_url: str,
    ed_signature: str,
    content_length: int,
    min_system_version: str = "14.0",
    release_notes_url: str | None = None,
    notes_text: str | None = None,
    pub_date: str | None = None,
) -> str:
    """Render a valid Sparkle 2 RSS 2.0 appcast XML string."""
    normalized_version = version.strip().lstrip("vV")
    if not normalized_version:
        raise ValueError("Version cannot be empty.")
    normalized_build = str(build_number).strip()
    if not normalized_build.isdigit():
        raise ValueError(f"Build number must be numeric, got {build_number!r}.")

    effective_pub_date = pub_date or email.utils.formatdate(usegmt=True)

    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        f'<rss version="2.0" xmlns:sparkle="{SPARKLE_NS}" xmlns:dc="{DC_NS}">',
        "  <channel>",
        "    <title>AirLatch</title>",
        "    <link>https://airlatch.sthfun.app/</link>",
        "    <description>Local Bluetooth proximity lock &amp; unlock for Mac and iPhone.</description>",
        "    <language>en</language>",
        "    <item>",
        f"      <title>{escape(f'AirLatch v{normalized_version} (build {normalized_build})')}</title>",
        f"      <pubDate>{escape(effective_pub_date)}</pubDate>",
        f"      <sparkle:version>{escape(normalized_build)}</sparkle:version>",
        f"      <sparkle:shortVersionString>{escape(normalized_version)}</sparkle:shortVersionString>",
        f"      <sparkle:minimumSystemVersion>{escape(min_system_version)}</sparkle:minimumSystemVersion>",
    ]

    if release_notes_url:
        escaped_notes_url = escape(release_notes_url)
        lines.append(f"      <link>{escaped_notes_url}</link>")
        lines.append(f"      <sparkle:releaseNotesLink>{escaped_notes_url}</sparkle:releaseNotesLink>")

    if notes_text and notes_text.strip():
        escaped_notes = escape(notes_text.strip())
        lines.append(f"      <description>{escaped_notes}</description>")

    lines.append(
        "      <enclosure "
        f"url={quoteattr(download_url)} "
        f"sparkle:version={quoteattr(normalized_build)} "
        f"sparkle:shortVersionString={quoteattr(normalized_version)} "
        f"sparkle:edSignature={quoteattr(ed_signature)} "
        f'length="{content_length}" '
        'type="application/octet-stream" />'
    )
    lines.extend(
        [
            "    </item>",
            "  </channel>",
            "</rss>",
            "",
        ]
    )

    xml_text = "\n".join(lines)
    # Parse once to guarantee well-formed XML output.
    ET.fromstring(xml_text.encode("utf-8"))
    return xml_text


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate signed Sparkle appcast.xml for AirLatch.")
    parser.add_argument("--dmg", required=True, type=pathlib.Path, help="Path to the notarized macOS DMG.")
    parser.add_argument("--version", required=True, help="Marketing version (e.g. 1.0.1).")
    parser.add_argument("--build-number", required=True, help="Numeric CFBundleVersion (e.g. 42).")
    parser.add_argument("--download-url", required=True, help="Public HTTPS download URL for the DMG.")
    parser.add_argument("--release-notes-url", default=None, help="Optional release notes URL.")
    parser.add_argument("--min-system-version", default="14.0", help="Minimum macOS version.")
    parser.add_argument("--notes-file", type=pathlib.Path, default=None, help="Optional plain text/markdown notes.")
    parser.add_argument("--pub-date", default=None, help="Optional RFC 2822 publication timestamp.")
    parser.add_argument(
        "--private-key-env",
        default="SPARKLE_EDDSA_PRIVATE_KEY",
        help="Environment variable containing the Sparkle Ed25519 private key.",
    )
    parser.add_argument(
        "--private-key-file",
        type=pathlib.Path,
        default=None,
        help="Optional path to a file containing the Sparkle Ed25519 private key.",
    )
    parser.add_argument("--out", required=True, type=pathlib.Path, help="Output appcast.xml path.")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.private_key_file is not None:
        secret_text = args.private_key_file.read_text(encoding="utf-8")
    else:
        secret_text = os.environ.get(args.private_key_env, "")
        if not secret_text.strip():
            print(
                f"Error: Missing Ed25519 private key in --private-key-file or ${args.private_key_env}.",
                file=sys.stderr,
            )
            return 1

    notes_text = None
    if args.notes_file is not None and args.notes_file.is_file():
        notes_text = args.notes_file.read_text(encoding="utf-8")

    ed_sig, length, pub_b64 = sign_archive(args.dmg, secret_text)
    xml_text = render_appcast_xml(
        version=args.version,
        build_number=args.build_number,
        download_url=args.download_url,
        ed_signature=ed_sig,
        content_length=length,
        min_system_version=args.min_system_version,
        release_notes_url=args.release_notes_url,
        notes_text=notes_text,
        pub_date=args.pub_date,
    )

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(xml_text, encoding="utf-8")
    print(f"Generated {args.out} (length={length}, pubKey={pub_b64})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
