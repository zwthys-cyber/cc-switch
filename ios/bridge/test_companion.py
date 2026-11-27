import json
import os
import sqlite3
import subprocess
import tempfile
import threading
import unittest
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch

from companion import ProviderStore, make_server


class CompanionTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name)
        self.database = self.path / "cc-switch.db"
        self.settings = self.path / "settings.json"
        with sqlite3.connect(self.database) as connection:
            connection.executescript("""
                CREATE TABLE providers (
                    id TEXT, app_type TEXT, name TEXT, settings_config TEXT,
                    is_current INT, sort_index INT, created_at INT
                );
                INSERT INTO providers VALUES
                    ('old', 'codex', 'Old', 'private-key', 1, 2, 2),
                    ('--candidate', 'codex', 'Candidate', 'private-key', 0, 1, 1),
                    ('other', 'claude', 'Other', 'private-key', 1, 1, 1);
            """)
        self.server = make_server(0, "test-token", ProviderStore(self.path, "/test/cc-switch"))
        worker = threading.Thread(target=self.server.serve_forever, daemon=True)
        worker.start()
        self.addCleanup(worker.join, 5)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def request(self, method="GET", body=None, token="test-token"):
        connection = HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
        headers = {"Authorization": f"Bearer {token}", "Content-Type": "application/json"}
        try:
            connection.request(method, "/v1/providers/codex", body=body, headers=headers)
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def test_listing_prefers_a_valid_device_selection_and_omits_secrets(self):
        self.settings.write_text('{"currentProviderCodex": "--candidate"}')
        status, result = self.request()
        self.assertEqual(status, 200)
        self.assertEqual(result["providers"], [
            {"id": "--candidate", "name": "Candidate", "isCurrent": True},
            {"id": "old", "name": "Old", "isCurrent": False},
        ])

    @patch("companion.subprocess.run")
    def test_switches_with_argument_boundary_and_refreshes_state(self, run):
        def record_selection(*_args, **_kwargs):
            self.settings.write_text('{"currentProviderCodex": "--candidate"}')

        run.side_effect = record_selection
        status, result = self.request("POST", '{"id":"--candidate"}')
        self.assertEqual(status, 200)
        self.assertTrue(result["providers"][0]["isCurrent"])
        self.assertEqual(run.call_args.args[0], [
            "/test/cc-switch", "--app", "codex", "provider", "switch", "--", "--candidate"
        ])
        self.request("POST", '{"id":"--candidate"}')
        run.assert_called_once()

    @patch("companion.subprocess.run")
    def test_invalid_requests_and_unknown_ids_never_invoke_cli(self, run):
        self.assertEqual(self.request("POST", '{"id":"old"}', "bad-token")[0], 401)
        self.assertEqual(self.request("POST", '[]')[0], 400)
        self.assertEqual(self.request("POST", '{"id":"other"}')[0], 404)
        run.assert_not_called()


class HostCLITest(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("COMPANION_TEST_CLI"), "requires a real CC Switch CLI")
    def test_switch_writes_claude_code_config(self):
        executable = os.environ["COMPANION_TEST_CLI"]
        with tempfile.TemporaryDirectory() as temporary:
            config = Path(temporary).resolve() / "cc-switch"
            claude = config.parent / "claude"
            claude.mkdir()
            with patch.dict(os.environ, {
                "CC_SWITCH_CONFIG_DIR": str(config), "CLAUDE_CONFIG_DIR": str(claude),
            }):
                for identifier in ("first", "second"):
                    subprocess.run([
                        executable, "--app", "claude", "provider", "add",
                        "--id", identifier, "--name", identifier.title(),
                        "--base-url", f"https://{identifier}.example.invalid",
                        "--api-key", f"fixture-{identifier}",
                    ], check=True, timeout=25, stdin=subprocess.DEVNULL)
                store = ProviderStore(config, executable)
                store.activate("claude", "first")
                providers = store.activate("claude", "second")

            settings = json.loads((claude / "settings.json").read_text())
            self.assertEqual(settings["env"]["ANTHROPIC_BASE_URL"], "https://second.example.invalid")
            self.assertEqual([entry["id"] for entry in providers if entry["isCurrent"]], ["second"])
