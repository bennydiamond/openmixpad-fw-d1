"""A small WebSocket client for the dev Home Assistant: the instance language, and the translations the instance itself gives."""

from __future__ import annotations

import json
from typing import Any

from websockets.sync.client import connect

URL = "ws://localhost:8123/api/websocket"


class HAWebSocket:
    def __init__(self, token: str) -> None:
        self.ws = connect(URL, open_timeout=10, max_size=32 * 1024 * 1024)
        self._id = 0
        json.loads(self.ws.recv(timeout=10))  # auth_required
        self.ws.send(json.dumps({"type": "auth", "access_token": token}))
        res = json.loads(self.ws.recv(timeout=10))
        if res.get("type") != "auth_ok":
            raise RuntimeError(f"Home Assistant refused the token: {res}")

    def command(self, type_: str, **fields: Any) -> Any:
        self._id += 1
        mid = self._id
        self.ws.send(json.dumps({"id": mid, "type": type_, **fields}))
        while True:
            msg = json.loads(self.ws.recv(timeout=60))
            if msg.get("id") == mid:
                if not msg.get("success"):
                    raise RuntimeError(f"{type_}: {msg.get('error')}")
                return msg.get("result")

    def language(self) -> str:
        return self.command("get_config")["language"]

    def set_language(self, language: str) -> None:
        self.command("config/core/update", language=language)

    def words(self, language: str) -> dict[str, str]:
        """The state words of the instance in `language` (what its own translation helper gives, English where a key is missing)."""
        res = self.command("frontend/get_translations", language=language, category="entity_component")
        return res["resources"]

    def close(self) -> None:
        self.ws.close()
