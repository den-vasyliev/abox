#!/usr/bin/env bash
# Port-forwards for the demo's pages, restarted if they are already running.
set -u
fwd() { # port namespace service remote-port
  pkill -f "port-forward svc/$3 $1:" 2>/dev/null
  nohup kubectl -n "$2" port-forward "svc/$3" "$1:$4" </dev/null >"/tmp/ui-$3.log" 2>&1 &
}
fwd 8008 matrix cinny 80
fwd 6167 matrix matrix 6167
fwd 8233 temporal temporal 8233
fwd 8001 ego ego 8001
fwd 8090 alwayson alwayson 8090
make studio >/dev/null 2>&1
sleep 5
for p in "8090 alwayson" "8008 chat" "8233 Temporal" "8080 AX-Studio" "8001 ego"; do
  set -- $p
  printf '%-10s http://127.0.0.1:%s  %s\n' "$2" "$1" "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/")"
done
