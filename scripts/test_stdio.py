"""Exercise both public transports without prompting for Mac permissions."""
import json
import subprocess
import sys

binary = sys.argv[1]
with subprocess.Popen([binary, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
    def send(method, params=None, request_id=1):
        message = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if request_id is not None:
            message["id"] = request_id
        print(json.dumps(message), file=server.stdin, flush=True)
        if request_id is not None:
            reply = json.loads(server.stdout.readline())
            assert reply["id"] == request_id
            return reply

    init = send("initialize", {"protocolVersion": "2025-11-25"})
    assert init["result"]["capabilities"] == {"tools": {}}
    send("notifications/initialized", request_id=None)
    tools = send("tools/list")["result"]["tools"]
    assert {t["name"] for t in tools} == {"observe", "act", "stop"}
    for args in ({"mode": "Drive"}, {"approve": True}, {"window": 1}, {"seek": "Colour"}):
        assert send("tools/call", {"name": "observe", "arguments": args})["result"]["isError"]
    assert send("tools/call", {"name": "act", "arguments": {}})["result"]["isError"]
    assert "error" in send("unknown")
    assert not send("tools/call", {"name": "stop"})["result"]["isError"]
    assert send("tools/call", {"name": "observe"})["result"]["isError"]
    server.stdin.close()
    assert server.wait(timeout=5) == 0

with subprocess.Popen([binary, "session"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
    for line in ["[]", '{"tool":"act","command":"type hi"}', '{"tool":"stop"}']:
        print(line, file=server.stdin, flush=True)
        reply = json.loads(server.stdout.readline())
        if "stop" in line:
            assert reply["stopped"]
        else:
            assert "error" in reply
    server.stdin.close()
    assert server.wait(timeout=5) == 0
for command in ("session", "session-2"):
    with subprocess.Popen([binary, command], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True) as server:
        for seek in (True, "", "x" * 129, "   ", "\nColour", "Colour\t"):
            print(json.dumps({"tool": "observe", "seek": seek}), file=server.stdin, flush=True)
            error = json.loads(server.stdout.readline())["error"]
            if command == "session-2":
                assert "seek" in error
        print('{"tool":"stop"}', file=server.stdin, flush=True)
        assert json.loads(server.stdout.readline())["stopped"]
        server.stdin.close()
        assert server.wait(timeout=5) == 0
print("stdio checks passed")
