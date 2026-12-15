"""The two install doors keep separate app lists; they must still agree."""

from pathlib import Path
import subprocess
import unittest

import yaml


DOMAIN = "apps.test"
REPO = Path(__file__).resolve().parents[3]


def environments(*args):
    rendered = subprocess.check_output(["helm", "template", *args], text=True)
    return {
        doc["metadata"]["name"]: {
            "namespace": doc["spec"]["destination"]["namespace"],
            "source": doc["spec"]["source"],
        }
        for doc in yaml.safe_load_all(rendered) if doc
    }


class DoorParityTest(unittest.TestCase):
    maxDiff = None

    def test_both_doors_render_the_same_environment_applications(self):
        fsc = environments(
            "bootstrap", str(REPO / "bootstrap"),
            "--set", f"deployer.domain={DOMAIN}",
            "--show-only", "templates/app-environments.yaml",
        )
        validated_pattern = environments(
            "app-environments", str(REPO / "components/app-environments"),
            "--set", f"domain={DOMAIN}",
        )
        self.assertEqual(fsc, validated_pattern)
