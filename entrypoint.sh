#!/bin/sh
# Starts sshd in the foreground (tini is pid 1). The host key must be mounted: there is
# deliberately no fallback that generates one, a key that changes per start breaks every client.
set -eu

host_key=/run/ssh-host/ssh_host_ed25519_key

if [ ! -r "$host_key" ]; then
    echo "entrypoint: host key $host_key is missing or unreadable; mount it, it is never generated" >&2
    exit 1
fi

# No keys mounted means nobody can log in; say so, but let sshd start (keys can arrive later).
if [ -z "$(ls -A /run/ssh-authorized 2>/dev/null)" ]; then
    echo "entrypoint: warning: /run/ssh-authorized is empty, every login will be refused" >&2
fi

exec /usr/sbin/sshd -D -e
