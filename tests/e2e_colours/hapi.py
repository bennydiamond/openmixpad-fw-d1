"""A small client for the dev Home Assistant (scripts/ha.sh up). Its access token lives in memory only."""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

BASE = "http://localhost:8123"
CLIENT = BASE + "/"
ROOT = Path(__file__).resolve().parents[2]


class HomeAssistant:
    def __init__(self) -> None:
        self.token = ""

    def _call(self, path: str, data: Any = None, *, form: bool = False, method: str | None = None, _retry: bool = True) -> Any:
        headers: dict[str, str] = {}
        body = None
        if data is not None:
            if form:
                body = urllib.parse.urlencode(data).encode()
                headers["Content-Type"] = "application/x-www-form-urlencoded"
            else:
                body = json.dumps(data).encode()
                headers["Content-Type"] = "application/json"
        if self.token:
            headers["Authorization"] = "Bearer " + self.token
        req = urllib.request.Request(BASE + path, data=body, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as e:
            # access tokens last 30 minutes in Home Assistant; a long run signs in again
            if e.code == 401 and self.token and _retry and not path.startswith("/auth/"):
                self.login()
                return self._call(path, data, form=form, method=method, _retry=False)
            raise RuntimeError(f"HA {method or 'GET'} {path}: {e.code} {e.read()[:200]!r}") from e
        return json.loads(raw) if raw else None

    def login(self) -> None:
        # The dev sign-in is documented in the header of scripts/ha.sh.
        header = (ROOT / "scripts" / "ha.sh").read_text().split("set -euo")[0]
        user = re.search(r'user "([^"]+)"', header)
        pw = re.search(r'password "([^"]+)"', header)
        if not user or not pw:
            raise RuntimeError("the dev sign-in is not in the header of scripts/ha.sh")
        flow = self._call("/auth/login_flow", {"client_id": CLIENT, "handler": ["homeassistant", None], "redirect_uri": CLIENT})
        res = self._call(
            "/auth/login_flow/" + flow["flow_id"],
            {"username": user.group(1), "password": pw.group(1), "client_id": CLIENT},
        )
        tok = self._call("/auth/token", {"grant_type": "authorization_code", "code": res["result"], "client_id": CLIENT}, form=True)
        self.token = tok["access_token"]

    def version(self) -> str:
        return self._call("/api/config")["version"]

    def set_state(self, entity_id: str, state: str, attributes: dict[str, Any] | None = None) -> None:
        self._call(f"/api/states/{entity_id}", {"state": state, "attributes": attributes or {}}, method="POST")

    def delete_state(self, entity_id: str) -> None:
        try:
            self._call(f"/api/states/{entity_id}", method="DELETE")
        except RuntimeError:
            pass

    def states(self) -> list[dict[str, Any]]:
        return self._call("/api/states")

    def _entry(self) -> str:
        entries = [e for e in self._call("/api/config/config_entries/entry") if e["domain"] == "openmixpad"]
        if not entries:
            raise RuntimeError("the openmixpad integration is not set up in the dev Home Assistant")
        return entries[0]["entry_id"]

    def allowlist(self) -> list[str]:
        flow = self._call("/api/config/config_entries/options/flow", {"handler": self._entry()}, method="POST")
        try:
            return list(flow["data_schema"][0].get("default") or [])
        finally:
            self._call("/api/config/config_entries/options/flow/" + flow["flow_id"], method="DELETE")

    def set_allowlist(self, ids: list[str]) -> None:
        flow = self._call("/api/config/config_entries/options/flow", {"handler": self._entry()}, method="POST")
        res = self._call("/api/config/config_entries/options/flow/" + flow["flow_id"], {"exposed_entities": ids}, method="POST")
        if res.get("type") != "create_entry":
            raise RuntimeError(f"saving the allowlist failed: {res}")
