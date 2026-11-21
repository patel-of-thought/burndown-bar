#!/usr/bin/env python3
"""Inspect the official installed ACP server without sending a model prompt.

Uses the agent's native cached sign-in. Never reads credential files or calls
the desktop app's internal API. Requires Python 3 and `agy` on PATH.
"""
import json
import os
import selectors
import signal
import subprocess
import tempfile
import time


def main():
    with tempfile.TemporaryDirectory(prefix="burndownbar-acp-") as directory:
        process = subprocess.Popen(
            ["agy", "acp", "--disable-telemetry"], cwd=directory,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, start_new_session=True,
        )
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        pending = b""
        commands = set()

        def send(request_id, method, params):
            message = dict(jsonrpc="2.0", id=request_id, method=method, params=params)
            process.stdin.write((json.dumps(message) + "\n").encode())
            process.stdin.flush()

        def receive(request_id):
            nonlocal pending
            deadline = time.monotonic() + 45
            while time.monotonic() < deadline:
                if b"\n" not in pending:
                    if not selector.select(timeout=1):
                        continue
                    chunk = os.read(process.stdout.fileno(), 65536)
                    if not chunk:
                        raise RuntimeError("ACP server exited before responding")
                    pending += chunk
                    continue
                line, pending = pending.split(b"\n", 1)
                message = json.loads(line)
                update = message.get("params", {}).get("update", {})
                if update.get("sessionUpdate") == "available_commands_update":
                    commands.update(c["name"] for c in update.get("availableCommands", []))
                if "method" in message and "id" in message:
                    response = dict(jsonrpc="2.0", id=message["id"],
                                    error=dict(code=-32601, message="Unsupported client method"))
                    process.stdin.write((json.dumps(response) + "\n").encode())
                    process.stdin.flush()
                if message.get("id") == request_id and "method" not in message:
                    if "error" in message:
                        # Do not print arbitrary server errors, which may contain account data.
                        raise RuntimeError("ACP request failed (code %s)" % message["error"].get("code"))
                    return message["result"]
            raise TimeoutError("ACP response timed out")

        try:
            send(1, "initialize", dict(protocolVersion=1, clientCapabilities={},
                 clientInfo=dict(name="burndownbar-quota-probe", version="0.1")))
            initialization = receive(1)
            print(json.dumps({"agent": initialization.get("agentInfo"),
                              "capabilities": initialization.get("agentCapabilities"),
                              "authMethods": [a["id"] for a in initialization.get("authMethods", [])]}, indent=2))
            send(2, "session/new", dict(cwd=directory, mcpServers=[]))
            session = receive(2)
            # A list round trip drains command notifications queued after session/new.
            capabilities = initialization.get("agentCapabilities", {})
            if "list" in capabilities.get("sessionCapabilities", {}):
                send(3, "session/list", dict(cwd=directory))
                receive(3)
            print(json.dumps({"sessionFields": sorted(session),
                              "commands": sorted(commands),
                              "usageCommandAdvertised": bool(commands & {"usage", "quota"}),
                              "note": "No model prompt sent. Missing commands do not prove that no private extension exists."}, indent=2))
        finally:
            selector.close()
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()


if __name__ == "__main__":
    main()
