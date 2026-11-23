"""A client for the device's web API. The password comes from MIXPAD_WEB_PASSWORD and is never stored."""

from __future__ import annotations

import http.cookiejar
import json
import os
import ssl
import time
import urllib.error
import urllib.request
from typing import Any


class Device:
    def __init__(self, host: str) -> None:
        self.base = f"https://{host}"
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE  # the device's own self-signed certificate
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()), urllib.request.HTTPSHandler(context=ctx)
        )

    def call(self, method: str, path: str, data: Any = None, *, raw: bool = False, timeout: float = 30) -> Any:
        body = json.dumps(data).encode() if data is not None else None
        req = urllib.request.Request(self.base + path, data=body, method=method)
        if body is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with self.opener.open(req, timeout=timeout) as resp:
                out = resp.read()
        except urllib.error.HTTPError as e:
            return {"_status": e.code, "_body": e.read().decode(errors="replace")} if not raw else None
        if raw:
            return out
        return json.loads(out) if out else None

    def login(self) -> None:
        pw = os.environ.get("MIXPAD_WEB_PASSWORD", "")
        if not pw:
            raise RuntimeError("set MIXPAD_WEB_PASSWORD to the device's web password")
        res = self.call("POST", "/api/auth/login", {"password": pw})
        if not res or not res.get("authenticated"):
            raise RuntimeError(f"the device refused the web password: {res}")

    # ---- what the tests use ----
    def entities(self) -> dict[str, dict[str, Any]]:
        res = self.call("GET", "/api/ha/entities")
        return {e["entity_id"]: e for e in res.get("entities", [])}

    def wait_state(self, entity_id: str, state: str, timeout: float = 12) -> bool:
        """Waits until the device knows the entity in `state`."""
        end = time.time() + timeout
        while time.time() < end:
            e = self.entities().get(entity_id)
            if e is not None and e.get("state") == state:
                return True
            time.sleep(0.25)
        return False

    def preview(self, slot: dict[str, Any]) -> tuple[int, bytes | None, str]:
        """Draws a draft widget offscreen: (HTTP status, the PNG, the error text)."""
        res = self.call("POST", "/api/screen/preview", {"slot": slot})
        if isinstance(res, dict) and "_status" in res:
            return res["_status"], None, res["_body"]
        png = self.call("GET", "/api/screen/preview", raw=True)
        return 200, png, ""

    def shot(self) -> bytes:
        return self.call("GET", "/api/screen/shot", raw=True)

    def ui_config(self) -> dict[str, str]:
        return self.call("GET", "/api/config/ui")["settings"]

    def set_ui_config(self, values: dict[str, str]) -> Any:
        return self.call("PUT", "/api/config/ui", values)

    def home(self) -> None:
        self.call("POST", "/api/screen", {"command": "home"})

    def wake(self) -> None:
        self.call("POST", "/api/screen", {"command": "wake"})


def ssh_run(command: str, timeout: float = 20) -> str:
    """Runs a read-only command on the device over SSH with the identity scripts/local.env names (memory figures only)."""
    import subprocess
    from pathlib import Path

    root = Path(__file__).resolve().parents[2]
    env: dict[str, str] = {}
    for line in (root / "scripts" / "local.env").read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip()
    cmd = [
        "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "LogLevel=ERROR",
        "-i", str(root / env["SSH_IDENTITY_FILE"]), env["MIXPAD_DEVICE"], command,
    ]  # fmt: skip
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout


def gui_rss_kb() -> int:
    """The resident memory of the UI process, in kB (0 when it cannot be read)."""
    out = ssh_run("for p in $(pidof mixpad_gui); do grep VmRSS /proc/$p/status; done")
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1].isdigit():
            return int(parts[1])
    return 0
