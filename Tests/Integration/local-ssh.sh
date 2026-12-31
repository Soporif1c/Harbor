#!/bin/zsh
# End-to-end test: test fixture uses stdio only, with disposable keys and no listening port.
set -eu
mkdir -p .build
d=$(mktemp -d "/private/tmp/harbor-check.XXXXXXXX")
trap 'if [[ -S "$d/ssh" ]]; then ssh -F /dev/null -S "$d/ssh" -O exit -- harbor.invalid; fi; if [[ -f "$d/log" ]]; then tail -10 "$d/log"; fi; /usr/bin/find "$d" -depth -delete' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$d/server"
ssh-keygen -q -t ed25519 -N '' -f "$d/client"
echo "harbor.invalid $(cat "$d/server.pub")" > "$d/known_hosts"
ssh -F /dev/null -M -S "$d/ssh" -o ControlPersist=no -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o IdentitiesOnly=yes -i "$d/client" -o IdentityAgent=none -o BatchMode=yes -o "UserKnownHostsFile=$d/known_hosts" -o "ProxyCommand=node Tests/Integration/fixture.cjs $d 2>$d/log" -N -- harbor.invalid &
master=$!
for i in {1..100}; do
  [[ -S "$d/ssh" ]] && break
  kill -0 "$master" || exit 1
  sleep 0.05
done
if [[ ! -S "$d/ssh" ]]; then kill "$master"; exit 1; fi
HARBOR_TEST_PEER="$d" HARBOR_TEST_SOCKET="$d/ssh" ./swift-local test "$@"
