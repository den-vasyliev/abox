"""A clean chat for the operator: join the agent's rooms, leave the server's
notice room. The password is read from the cluster and never printed."""
import base64, json, subprocess, time, urllib.error, urllib.parse, urllib.request

PORT = 16167
BASE = f"http://127.0.0.1:{PORT}/_matrix/client/v3"
ROOMS = ("alwayson", "bus-reflection", "bus-reasoning", "bus-rca")
SERVER = "abox.local"


def call(method, path, token=None, body=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = None if body is None else json.dumps(body).encode()
    with urllib.request.urlopen(urllib.request.Request(BASE + path, data, headers, method=method), timeout=30) as reply:
        return json.loads(reply.read() or b"{}")


def room_id(alias):
    try:
        return call("GET", "/directory/room/" + urllib.parse.quote(f"#{alias}:{SERVER}", safe=""))["room_id"]
    except urllib.error.HTTPError as err:
        if err.code == 404:
            return None
        raise


password = base64.b64decode(subprocess.check_output(
    ["kubectl", "-n", "alwayson", "get", "secret", "alwayson-matrix", "-o", "jsonpath={.data.operator-password}"])).decode()
forward = subprocess.Popen(["kubectl", "-n", "matrix", "port-forward", "svc/matrix", f"{PORT}:6167"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(3)
    token = call("POST", "/login", body={"type": "m.login.password", "identifier": {"type": "m.id.user", "user": "operator"},
                                         "password": password})["access_token"]
    try:
        deadline = time.time() + 300
        while True:
            ids = {name: room_id(name) for name in ROOMS}
            if all(ids.values()) or time.time() > deadline:
                break
            time.sleep(5)
        for name, rid in ids.items():
            if rid is None:
                print(f"matrix-clean: #{name} is not there yet")
                continue
            call("POST", "/join/" + urllib.parse.quote(rid, safe=""), token, {})
        admin = room_id("admins")
        if admin and admin in call("GET", "/joined_rooms", token)["joined_rooms"]:
            quoted = urllib.parse.quote(admin, safe="")
            call("POST", f"/rooms/{quoted}/leave", token, {})
            call("POST", f"/rooms/{quoted}/forget", token, {})
        print("matrix-clean: operator is in", len(call("GET", "/joined_rooms", token)["joined_rooms"]), "rooms")
    finally:
        call("POST", "/logout", token, {})
finally:
    forward.kill()
