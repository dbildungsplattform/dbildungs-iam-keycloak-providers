from pathlib import Path
import re
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
POM_VERSION = re.search(r"<keycloak\.version>([^<]+)</keycloak\.version>",
                        (SCRIPTS.parent / "pom.xml").read_text()).group(1)


class CheckKeycloakVersionTest(unittest.TestCase):
    def check(self, dockerfile):
        with tempfile.NamedTemporaryFile("w", suffix="Dockerfile") as file:
            file.write(dockerfile)
            file.flush()
            return subprocess.run(["bash", str(SCRIPTS / "check-keycloak-version.sh"), file.name],
                                  capture_output=True, text=True, timeout=15)

    def test_accepts_matching_version_and_ignores_image_revision_suffix(self):
        for tag in [POM_VERSION, f"{POM_VERSION}-1", f"{POM_VERSION}-12"]:
            with self.subTest(tag=tag):
                result = self.check(f"FROM scratch AS spsh-providers\nFROM quay.io/keycloak/keycloak:{tag} AS base\n")

                self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_different_version(self):
        result = self.check("FROM quay.io/keycloak/keycloak:1.0.0-1 AS base\n")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"pom.xml keycloak.version is {POM_VERSION}", result.stderr)
        self.assertIn("Keycloak 1.0.0 (image tag 1.0.0-1)", result.stderr)

    def test_rejects_dockerfile_without_keycloak_base_image(self):
        result = self.check("FROM busybox\n")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No 'FROM quay.io/keycloak/keycloak:<tag>' line", result.stderr)


if __name__ == "__main__":
    unittest.main()
