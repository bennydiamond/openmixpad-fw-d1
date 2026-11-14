#!/usr/bin/env python3
"""Stand-in for mixpad_uid, to drive the Flutter UI preview from a terminal.

The UI connects to /tmp/mixpad_ui.sock and falls back to 127.0.0.1:9090. The simulator container
shares the host network, so this listens on :9090. Each line typed here is sent to the UI:

  switch                    -> {"cmd":"set_entity_name","name":<name>,"mode":"switch"}
  dimmer                    -> same with mode dimmer
  name Kitchen              -> change the entity name, keep the mode
  raw {"cmd":"..."}         -> send a JSON line as is
  quit
"""
import argparse
import json
import socket
import sys
import threading

PORT = 9090
state = {"name": "Preview", "mode": "dimmer"}
clients = []
lock = threading.Lock()


def config_line():
    return json.dumps({"cmd": "set_entity_name", **state}) + "\n"


def send_all(line):
    with lock:
        for c in list(clients):
            try:
                c.sendall(line.encode())
            except OSError:
                clients.remove(c)


def accept(srv):
    while True:
        conn, _ = srv.accept()
        with lock:
            clients.append(conn)
        print("UI connected")
        conn.sendall(config_line().encode())


def main():
    parser = argparse.ArgumentParser(description="Stand-in for mixpad_uid")
    parser.add_argument("--mode", choices=("dimmer", "switch"), default="dimmer")
    parser.add_argument("--name", default="Preview")
    args = parser.parse_args()
    state["mode"], state["name"] = args.mode, args.name
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(4)
    threading.Thread(target=accept, args=(srv,), daemon=True).start()
    print(__doc__)
    for raw in sys.stdin:
        cmd, _, arg = raw.strip().partition(" ")
        if cmd in ("switch", "dimmer"):
            state["mode"] = cmd
            send_all(config_line())
        elif cmd == "name" and arg:
            state["name"] = arg
            send_all(config_line())
        elif cmd == "raw" and arg:
            send_all(arg + "\n")
        elif cmd == "quit":
            return
    # stdin closed (no terminal): keep serving until the caller stops us
    threading.Event().wait()


if __name__ == "__main__":
    main()
