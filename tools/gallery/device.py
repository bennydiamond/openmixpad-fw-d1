"""The device and the dev Home Assistant as the gallery capture needs them: expose entities, show a page, take
pictures and put everything back."""

from __future__ import annotations

import io
import json
import subprocess
import sys
import tarfile
import time
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests" / "e2e_colours"))

from devapi import Device  # noqa: E402
from hapi import HomeAssistant  # noqa: E402

FLOW = "/api/config/config_entries/options/flow"


def local_env() -> dict[str, str]:
    env: dict[str, str] = {}
    for line in (ROOT / "scripts" / "local.env").read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            key, value = line.split("=", 1)
            env[key.strip()] = value.strip()
    return env


class Rig:
    def __init__(self, host: str) -> None:
        env = local_env()
        self.ssh = [
            "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "LogLevel=ERROR",
            "-i", str(ROOT / env["SSH_IDENTITY_FILE"]), f"root@{host}",
        ]  # fmt: skip
        self.ha = HomeAssistant()
        self.ha.login()
        self.dev = Device(host)
        if not self.dev.call("GET", "/api/auth/status").get("authenticated"):
            self.dev.login()

    # ---- what the integration exposes to the device ----
    def entity_lists(self) -> tuple[list[str], list[str]]:
        flow = self.ha._call(FLOW, {"handler": self.ha._entry()}, method="POST")
        try:
            exposed = list(flow["data_schema"][0].get("default") or [])
            step = self.ha._call(f"{FLOW}/{flow['flow_id']}", {"exposed_entities": exposed}, method="POST")
            return exposed, list(step["data_schema"][0].get("default") or [])
        finally:
            self.ha._call(f"{FLOW}/{flow['flow_id']}", method="DELETE")

    def set_entity_lists(self, exposed: list[str], controllable: list[str]) -> None:
        flow = self.ha._call(FLOW, {"handler": self.ha._entry()}, method="POST")
        url = f"{FLOW}/{flow['flow_id']}"
        self.ha._call(url, {"exposed_entities": exposed}, method="POST")
        res = self.ha._call(url, {"controllable_entities": controllable}, method="POST")
        if res.get("type") != "create_entry":
            raise RuntimeError(f"saving the entity lists failed: {res}")

    def service(self, domain: str, name: str, entity_id: str, **data: Any) -> None:
        self.ha._call(f"/api/services/{domain}/{name}", {"entity_id": entity_id, **data}, method="POST")

    # ---- the screen ----
    def screen(self, command: str, x: int | None = None, y: int | None = None) -> None:
        body: dict[str, Any] = {"command": command}
        if x is not None:
            body.update(x=x, y=y)
        res = self.dev.call("POST", "/api/screen", body)
        if not res or not res.get("ok"):
            raise RuntimeError(f"screen {command}: {res}")

    def show(self, slots: list[dict[str, Any]], justify: str = "center") -> None:
        page = {"id": "page_0", "title": "", "layout": "widgets", "justify": justify, "slots": slots}
        res = self.dev.set_ui_config({"main_page": json.dumps(page, separators=(",", ":"))})
        if isinstance(res, dict) and res.get("_status"):
            raise RuntimeError(f"the page was refused: {res}")
        self.screen("wake")
        self.screen("home")

    def shot(self) -> bytes:
        done = subprocess.run(self.ssh + ["/oem/mixpad_drm_view grab"], capture_output=True, timeout=20, check=True)
        if not done.stdout.startswith(b"\x89PNG"):
            raise RuntimeError("the grab did not return a picture")
        return done.stdout

    def burst(self, seconds: float) -> tuple[subprocess.Popen[bytes], None]:
        """Starts grabbing as fast as the device can for `seconds`; `frames` collects the result."""
        script = (
            "d=/tmp/gallery_burst; rm -rf $d; mkdir $d; i=1000; read start _ </proc/uptime; "
            f"end=$(( ${{start%.*}} + {int(seconds) + 1} )); "
            "while :; do read t _ </proc/uptime; [ ${t%.*} -ge $end ] && break; "
            "/oem/mixpad_drm_view grab >$d/$i.png 2>/dev/null; echo $i $t >>$d/times; i=$((i+1)); done; "
            "cd $d && tar -cf - . ; rm -rf $d"
        )
        return subprocess.Popen(self.ssh + [script], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL), None

    @staticmethod
    def frames(proc: subprocess.Popen[bytes]) -> list[tuple[float, bytes]]:
        data, _ = proc.communicate(timeout=90)
        files: dict[str, bytes] = {}
        with tarfile.open(fileobj=io.BytesIO(data)) as tar:
            for member in tar:
                if member.isfile():
                    files[Path(member.name).name] = tar.extractfile(member).read()  # type: ignore[union-attr]
        out = []
        for line in files["times"].decode().split("\n"):
            if line:
                name, t = line.split()
                png = files.get(f"{name}.png", b"")
                if png.startswith(b"\x89PNG") and png.endswith(b"IEND\xaeB`\x82"):
                    out.append((float(t), png))
        return out

    def wait_entities(self, ids: list[str], timeout: float = 60) -> None:
        end = time.time() + timeout
        missing = ids
        while time.time() < end:
            have = self.dev.entities()
            missing = [i for i in ids if i not in have]
            if not missing:
                return
            time.sleep(1)
        raise RuntimeError("the device never saw: " + ", ".join(missing))
