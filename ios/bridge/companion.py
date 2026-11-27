#!/usr/bin/env python3
"""Loopback HTTP adapter for the CC Switch CLI. Serve it through an HTTPS proxy."""

import argparse
import hmac
import json
import os
import sqlite3
import subprocess
from contextlib import closing
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

TOOLS = {
    "claude": "currentProviderClaude",
    "codex": "currentProviderCodex",
    "gemini": "currentProviderGemini",
}


class ProviderStore:
    def __init__(self, directory, executable):
        self.directory = directory
        self.executable = executable

    def list(self, tool):
        database = (self.directory / "cc-switch.db").as_uri() + "?mode=ro"
        with closing(sqlite3.connect(database, uri=True, timeout=3)) as connection:
            rows = connection.execute(
                """SELECT id, name, is_current FROM providers WHERE app_type = ?
                   ORDER BY sort_index IS NULL, sort_index, created_at, id""",
                (tool,),
            ).fetchall()
        try:
            settings = json.loads((self.directory / "settings.json").read_text())
        except FileNotFoundError:
            settings = {}
        active = settings.get(TOOLS[tool]) if isinstance(settings, dict) else None
        if not any(row[0] == active for row in rows):
            active = next((identifier for identifier, _, current in rows if current), None)
        return [
            {"id": identifier, "name": name, "isCurrent": identifier == active}
            for identifier, name, _ in rows
        ]

    def activate(self, tool, identifier):
        providers = self.list(tool)
        current = next((item for item in providers if item["id"] == identifier), None)
        if current is None:
            raise LookupError
        if current["isCurrent"]:
            return providers
        subprocess.run(
            [self.executable, "--app", tool, "provider", "switch", "--", identifier],
            check=True,
            timeout=25,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env={**os.environ, "CC_SWITCH_CONFIG_DIR": str(self.directory)},
        )
        providers = self.list(tool)
        if not any(item["id"] == identifier and item["isCurrent"] for item in providers):
            raise RuntimeError("CLI did not report the selected provider as active")
        return providers


class CompanionHandler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(5)

    def reply(self, status, payload):
        data = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.handle_api(activate=False)

    def do_POST(self):
        self.handle_api(activate=True)

    def handle_api(self, *, activate):
        header = self.headers.get("Authorization", "").encode("utf-8")
        if not hmac.compare_digest(header, self.server.authorization):
            self.reply(401, {"error": "unauthorized"})
            return
        parts = self.path.split("/")
        if len(parts) != 4 or parts[:3] != ["", "v1", "providers"] or parts[3] not in TOOLS:
            self.reply(404, {"error": "unknown_route"})
            return
        tool = parts[3]
        if activate:
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 4096 or self.headers.get_content_type() != "application/json":
                    raise ValueError
                payload = json.loads(self.rfile.read(length))
                identifier = payload.get("id") if isinstance(payload, dict) else None
                if not isinstance(identifier, str) or not identifier or "\0" in identifier:
                    raise ValueError
            except (ValueError, TimeoutError):
                self.reply(400, {"error": "invalid_request"})
                return
        try:
            providers = self.server.store.activate(tool, identifier) if activate else self.server.store.list(tool)
        except LookupError:
            self.reply(404, {"error": "unknown_provider"})
            return
        except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError, RuntimeError):
            self.reply(502, {"error": "provider_unavailable"})
            return
        self.reply(200, {"providers": providers})


def make_server(port, token, store):
    server = HTTPServer(("127.0.0.1", port), CompanionHandler)
    server.authorization = f"Bearer {token}".encode()
    server.store = store
    return server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--cli", default="cc-switch")
    args = parser.parse_args()
    token = os.environ.get("CC_SWITCH_COMPANION_TOKEN", "")
    if len(token) < 32 or not token.isascii() or any(not 33 <= ord(c) <= 126 for c in token):
        parser.error("Set CC_SWITCH_COMPANION_TOKEN to a random ASCII token (at least 32 characters).")
    directory = Path(os.environ.get("CC_SWITCH_CONFIG_DIR", "~/.cc-switch")).expanduser().resolve()
    store = ProviderStore(directory, args.cli)
    with make_server(args.port, token, store) as server:
        server.serve_forever()


if __name__ == "__main__":
    main()
