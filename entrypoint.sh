#!/bin/sh
# Starts sshd in the foreground (tini is pid 1). The host key must be mounted: there is
# deliberately no fallback that generates one, a key that changes per start breaks every client.
#
# Optional lockdown, before sshd starts: /secrets becomes root 0700 and /local is emptied and made
# root 0755. Both belong to another uid when the orchestrator mounts them, and a runner user must
# not read or write them. It needs CHOWN and FOWNER (DAC_OVERRIDE when a directory in /local is
# not readable for others). Without them the image starts exactly as before and says so on stderr;
# LOCKDOWN_REQUIRED=1 turns that into a refusal to start. With SETPCAP as well, the extra
# capabilities are removed again before sshd is executed, so sshd keeps only SETUID, SETGID and
# SYS_CHROOT.
set -eu

host_key=/run/ssh-host/ssh_host_ed25519_key
secrets_dir=/secrets
local_dir=/local

if [ ! -r "$host_key" ]; then
    echo "entrypoint: host key $host_key is missing or unreadable; mount it, it is never generated" >&2
    exit 1
fi

# No keys mounted means nobody can log in; say so, but let sshd start (keys can arrive later).
if [ -z "$(ls -A /run/ssh-authorized 2>/dev/null)" ]; then
    echo "entrypoint: warning: /run/ssh-authorized is empty, every login will be refused" >&2
fi

cap_eff=$(sed -n 's/^CapEff:[[:space:]]*//p' /proc/self/status)

# have_cap <number>: is that capability (linux/capability.h) in the effective set?
have_cap() {
    [ -n "$cap_eff" ] && [ $(( 0x$cap_eff >> $1 & 1 )) -eq 1 ]
}

# Returns 0 when both directories are locked down; otherwise prints why on stderr and returns 1.
# Explicit returns: inside the `if` that calls it, `set -e` does not apply.
lockdown() {
    missing=
    have_cap 0 || missing="$missing CHOWN"
    have_cap 3 || missing="$missing FOWNER"
    if [ -n "$missing" ]; then
        echo "entrypoint: lockdown skipped: capabilities missing:$missing; $secrets_dir and $local_dir stay as mounted" >&2
        return 1
    fi
    for d in "$secrets_dir" "$local_dir"; do
        if [ ! -d "$d" ]; then
            echo "entrypoint: lockdown skipped: $d does not exist" >&2
            return 1
        fi
    done
    # /secrets: only the directory itself. Its content (tokens, sockets) is never touched.
    # /local: chown first, so root owns every entry and may delete it without DAC_OVERRIDE;
    # u+rwX repairs a directory without owner write; -xdev keeps find on the mounted filesystem.
    if chown root:root "$secrets_dir" && chmod 0700 "$secrets_dir" \
        && chown -R -h root:root "$local_dir" && chmod -R u+rwX "$local_dir" \
        && find "$local_dir" -xdev -mindepth 1 -delete && chmod 0755 "$local_dir"; then
        return 0
    fi
    echo "entrypoint: lockdown failed: $secrets_dir or $local_dir could not be changed (DAC_OVERRIDE missing?)" >&2
    return 1
}

if lockdown; then
    echo "entrypoint: lockdown done: $secrets_dir is root 0700, $local_dir is empty and root 0755" >&2
    if have_cap 8; then
        echo "entrypoint: dropping CHOWN, DAC_OVERRIDE, FOWNER and SETPCAP before sshd starts" >&2
        # Dropping from the bounding set is what counts: root regains every bounding capability
        # at exec, so lowering only the effective set would be undone by the exec of sshd.
        exec setpriv --inh-caps=-all --bounding-set=-chown,-dac_override,-fowner,-setpcap \
            /usr/sbin/sshd -D -e
    fi
    echo "entrypoint: SETPCAP is not granted, so sshd keeps the capabilities it was started with" >&2
elif [ "${LOCKDOWN_REQUIRED:-0}" = 1 ]; then
    echo "entrypoint: LOCKDOWN_REQUIRED=1 and the lockdown did not happen; refusing to start" >&2
    exit 1
fi

exec /usr/sbin/sshd -D -e
