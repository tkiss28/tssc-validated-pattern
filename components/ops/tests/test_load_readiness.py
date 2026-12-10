"""Exercise the rendered data loader without a cluster."""

import contextlib
import io
import os
from pathlib import Path
import subprocess
import textwrap
import unittest
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError, URLError


RHTPA = "https://tpa.test"
ISSUER = "https://sso.test/realms/backstage"
DISCOVERY = ISSUER + "/.well-known/openid-configuration"
TOKEN = ISSUER + "/token"


def http_error(url, status):
    return HTTPError(url, status, "", {}, io.BytesIO(b"unavailable"))


class LoadReadinessTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        chart = Path(__file__).resolve().parents[1]
        rendered = subprocess.check_output([
            "helm", "template", "ops", str(chart),
            "--show-only", "templates/load-lightwell-script.yaml",
        ], text=True)
        cls.script = compile(textwrap.dedent(rendered.split("  load.py: |\n", 1)[1]),
                             "load.py", "exec")

    def run_loader(self, exchanges, wait="900"):
        clock = 0
        remaining = iter(exchanges)
        output = io.StringIO()

        def sleep(seconds):
            nonlocal clock
            clock += seconds

        def request(req, **kwargs):
            url, result = next(remaining)
            self.assertEqual(getattr(req, "full_url", req), url)
            if isinstance(result, Exception):
                raise result
            response = MagicMock()
            response.__enter__.return_value.status = 200
            response.__enter__.return_value.read.return_value = result
            return response

        with patch.dict(os.environ, {"TPA_URL": RHTPA, "OIDC_ISSUER_URL": ISSUER,
                                     "OIDC_CLIENT_SECRET": "test", "TPA_WAIT_SECONDS": wait,
                                     "INGRESS_CA_BUNDLE": ""}), \
                patch("time.monotonic", lambda: clock), patch("time.sleep", sleep), \
                patch("urllib.request.urlopen", side_effect=request), \
                patch("glob.glob", return_value=[]), contextlib.redirect_stdout(output), \
                self.assertRaises(SystemExit) as error:
            exec(self.script, {})
        self.assertIsNone(next(remaining, None))
        return error.exception.code, output.getvalue(), clock

    def test_waits_for_both_routes_before_authenticating(self):
        discovery = b'{"token_endpoint": "' + TOKEN.encode() + b'"}'
        error, output, elapsed = self.run_loader([
            (DISCOVERY, http_error(DISCOVERY, 503)),
            (DISCOVERY, discovery), (RHTPA, URLError("connection refused")),
            (DISCOVERY, discovery), (RHTPA, http_error(RHTPA, 503)),
            (DISCOVERY, discovery), (RHTPA, b"<html>RHTPA</html>"),
            (DISCOVERY, discovery), (TOKEN, b'{"access_token": "test"}'),
        ])
        self.assertIn("are ready", output)
        self.assertEqual(elapsed, 45)
        self.assertEqual(error, "ERROR: no OSV files found in /data/osv/")

    def test_timeout_keeps_the_original_discovery_error(self):
        error, output, elapsed = self.run_loader([
            (DISCOVERY, http_error(DISCOVERY, 503)),
            (DISCOVERY, http_error(DISCOVERY, 503)),
        ], wait="2")
        self.assertIn("WARNING", output)
        self.assertEqual(elapsed, 2)
        self.assertEqual(error, "ERROR: OIDC discovery failed (503): unavailable")
