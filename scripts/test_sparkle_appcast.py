"""Unit tests for Sparkle appcast generation, Ed25519 signing, and Info.plist configuration."""

from __future__ import annotations

import base64
import pathlib
import plistlib
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

from generate_appcast import (
    PKCS8_ED25519_PREFIX,
    SPARKLE_NS,
    SPKI_ED25519_PREFIX,
    render_appcast_xml,
    sign_archive,
)

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent


class SparkleAppcastTests(unittest.TestCase):
    def _create_openssl_keypair(self, tmp_dir: pathlib.Path) -> tuple[str, bytes, bytes, bytes]:
        priv_pem = tmp_dir / "priv.pem"
        pub_pem = tmp_dir / "pub.pem"
        priv_der = tmp_dir / "priv.der"
        pub_der = tmp_dir / "pub.der"

        subprocess.run(["openssl", "genpkey", "-algorithm", "Ed25519", "-out", str(priv_pem)], check=True)
        subprocess.run(["openssl", "pkey", "-in", str(priv_pem), "-pubout", "-out", str(pub_pem)], check=True)
        subprocess.run(["openssl", "pkey", "-in", str(priv_pem), "-outform", "DER", "-out", str(priv_der)], check=True)
        subprocess.run(
            ["openssl", "pkey", "-pubin", "-in", str(pub_pem), "-outform", "DER", "-out", str(pub_der)],
            check=True,
        )

        priv_bytes = priv_der.read_bytes()
        pub_bytes = pub_der.read_bytes()
        seed32 = priv_bytes[len(PKCS8_ED25519_PREFIX) :]
        pub32 = pub_bytes[len(SPKI_ED25519_PREFIX) :]
        return priv_pem.read_text(encoding="utf-8"), seed32, pub32, pub_bytes

    def test_sign_archive_accepts_seed32_seed64_and_pem_and_verifies(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            pem_text, seed32, pub32, spki_der = self._create_openssl_keypair(tmp_dir)
            pub_der_path = tmp_dir / "verify_pub.der"
            pub_der_path.write_bytes(spki_der)

            dmg_path = tmp_dir / "AirLatch-v1.0.1-build42-macos.dmg"
            dmg_path.write_bytes(b"fake-dmg-payload-" * 128)

            formats = [
                base64.b64encode(seed32).decode("ascii"),
                base64.b64encode(seed32 + pub32).decode("ascii"),
                pem_text,
            ]
            expected_pub_b64 = base64.b64encode(pub32).decode("ascii")

            for secret_value in formats:
                sig_b64, length, pub_b64 = sign_archive(dmg_path, secret_value)
                self.assertEqual(length, dmg_path.stat().st_size)
                self.assertEqual(pub_b64, expected_pub_b64)
                sig_bytes = base64.b64decode(sig_b64, validate=True)
                self.assertEqual(len(sig_bytes), 64)

                sig_file = tmp_dir / "check.sig"
                sig_file.write_bytes(sig_bytes)
                verify = subprocess.run(
                    [
                        "openssl",
                        "pkeyutl",
                        "-verify",
                        "-rawin",
                        "-pubin",
                        "-keyform",
                        "DER",
                        "-inkey",
                        str(pub_der_path),
                        "-sigfile",
                        str(sig_file),
                        "-in",
                        str(dmg_path),
                    ],
                    capture_output=True,
                )
                self.assertEqual(verify.returncode, 0)

            tampered_dmg = tmp_dir / "tampered.dmg"
            tampered_dmg.write_bytes(dmg_path.read_bytes() + b"!")
            bad_verify = subprocess.run(
                [
                    "openssl",
                    "pkeyutl",
                    "-verify",
                    "-rawin",
                    "-pubin",
                    "-keyform",
                    "DER",
                    "-inkey",
                    str(pub_der_path),
                    "-sigfile",
                    str(tmp_dir / "check.sig"),
                    "-in",
                    str(tampered_dmg),
                ],
                capture_output=True,
            )
            self.assertNotEqual(bad_verify.returncode, 0)

    def test_render_appcast_xml_structure_and_escaping(self) -> None:
        xml_text = render_appcast_xml(
            version="v1.0.1",
            build_number="42",
            download_url="https://airlatch.sthfun.app/downloads/v1.0.1/AirLatch-v1.0.1-build42-macos.dmg",
            ed_signature="A" * 86 + "==",
            content_length=4194304,
            min_system_version="14.0",
            release_notes_url="https://github.com/sth-fun/AirLatch/releases/tag/v1.0.1?foo=1&bar=2",
            notes_text="Fixed pairing & BLE retries <details>",
            pub_date="Tue, 01 Dec 2026 06:00:00 GMT",
        )

        root = ET.fromstring(xml_text.encode("utf-8"))
        item = root.find("./channel/item")
        self.assertIsNotNone(item)

        self.assertEqual(item.findtext(f"{{{SPARKLE_NS}}}version"), "42")
        self.assertEqual(item.findtext(f"{{{SPARKLE_NS}}}shortVersionString"), "1.0.1")
        self.assertEqual(item.findtext(f"{{{SPARKLE_NS}}}minimumSystemVersion"), "14.0")
        self.assertEqual(
            item.findtext(f"{{{SPARKLE_NS}}}releaseNotesLink"),
            "https://github.com/sth-fun/AirLatch/releases/tag/v1.0.1?foo=1&bar=2",
        )
        enclosure = item.find("enclosure")
        self.assertIsNotNone(enclosure)
        self.assertEqual(
            enclosure.attrib["url"],
            "https://airlatch.sthfun.app/downloads/v1.0.1/AirLatch-v1.0.1-build42-macos.dmg",
        )
        self.assertEqual(enclosure.attrib["length"], "4194304")
        self.assertEqual(enclosure.attrib[f"{{{SPARKLE_NS}}}version"], "42")
        self.assertEqual(enclosure.attrib[f"{{{SPARKLE_NS}}}shortVersionString"], "1.0.1")
        self.assertEqual(enclosure.attrib[f"{{{SPARKLE_NS}}}edSignature"], "A" * 86 + "==")

    def test_mac_infoplist_sparkle_configuration(self) -> None:
        plist_path = REPO_ROOT / "Apps" / "AirLatchMac" / "Info.plist"
        plist = plistlib.loads(plist_path.read_bytes())

        self.assertEqual(plist.get("SUFeedURL"), "https://airlatch.sthfun.app/appcast.xml")
        pub_key = plist.get("SUPublicEDKey")
        self.assertIsInstance(pub_key, str)
        self.assertEqual(len(base64.b64decode(pub_key, validate=True)), 32)
        self.assertIs(plist.get("SUEnableAutomaticChecks"), True)
        self.assertIs(plist.get("SUAutomaticallyUpdate"), False)
        self.assertIs(plist.get("SUEnableSystemProfiling"), False)
        self.assertEqual(plist.get("SUScheduledCheckInterval"), 86400)


if __name__ == "__main__":
    unittest.main()
