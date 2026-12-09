"""x-ray tenants and agent keys for alwayson; see alwayson-xray.sh."""
import json, os, re, subprocess, time, urllib.error, urllib.request

admin = os.environ["XRAY_ADMIN_TOKEN"]
URL = "http://127.0.0.1:18099/mcp/admin"
forward = subprocess.Popen(["kubectl", "-n", "xray", "port-forward", "svc/xray", "18099:80"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def rpc(method, params, session=None, ident=1):
    headers = {"Authorization": "Bearer " + admin, "Content-Type": "application/json",
               "Accept": "application/json, text/event-stream"}
    if session:
        headers["Mcp-Session-Id"] = session
    body = {"jsonrpc": "2.0", "method": method, "params": params}
    if ident:
        body["id"] = ident
    reply = urllib.request.urlopen(urllib.request.Request(URL, json.dumps(body).encode(), headers), timeout=30)
    text, session = reply.read().decode(), reply.headers.get("Mcp-Session-Id") or session
    if "data:" in text:
        text = [line[5:] for line in text.split("\n") if line.startswith("data:")][-1]
    return (json.loads(text) if text.strip() else {}), session


try:
    time.sleep(3)
    _, session = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "abox", "version": "1"}})
    rpc("notifications/initialized", {}, session, None)

    def call(tool, args, ident=2):
        reply, _ = rpc("tools/call", {"name": tool, "arguments": args}, session, ident)
        result = reply.get("result", reply.get("error", {}))
        return json.dumps(result), bool(result.get("isError")) or "error" in reply

    # One tenant: the leader and its sub-agents share the memory.
    name = "alwayson"
    call("tenant_create", {"tenant": name})
    out, failed = call("agent_create", {"agent": name, "tenants": [name]})
    if failed:
        out, failed = call("agent_rotate", {"agent": name})
    key = re.search(r"xat_[A-Za-z0-9_-]+", out)
    if failed or not key:
        raise SystemExit(f"alwayson-xray: no key for {name}")
    # agent_create does not grant the tenant by itself
    call("agent_grant", {"agent": name, "tenant": name})
    for namespace, secret, labels in (("alwayson", "alwayson-xray", {}),
                                      ("ax-system", "alwayson-ate-xray", {"ax.io/credential": "true"})):
        manifest = {"apiVersion": "v1", "kind": "Secret",
                    "metadata": {"name": secret, "namespace": namespace, "labels": labels},
                    "stringData": {"MCP_XRAY_TOKEN": key.group(0)}}
        subprocess.run(["kubectl", "apply", "-f", "-"], input=json.dumps(manifest).encode(),
                       check=True, stdout=subprocess.DEVNULL)
        print(f"x-ray agent {name}: key stored in Secret {namespace}/{secret}")
finally:
    forward.kill()
