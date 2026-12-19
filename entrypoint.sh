#!/bin/sh
# Starts sshd in the foreground (tini is pid 1). The host key must be mounted: there is
# deliberately no fallback that generates one, a key that changes per start breaks every client.
#
# Optional lockdown, before sshd starts: /secrets becomes root 0700 and /local is emptied and made
# root 0755. Both belong to another uid when the orchestrator mounts them, and a runner user must
# not read or write them. It needs CHOWN and FOWNER; DAC_OVERRIDE is not needed (see lockdown()).
# Without them the image starts exactly as before and says so on stderr;
# LOCKDOWN_REQUIRED=1 turns that into a refusal to start. With SETPCAP as well, the extra
# capabilities are removed again before sshd is executed, so sshd keeps only SETUID, SETGID and
# SYS_CHROOT.
set -eu

host_key=/run/ssh-host/ssh_host_ed25519_key
secrets_dir=/secrets
local_dir=/local

case "${LOCKDOWN_REQUIRED:-0}" in
    0|1) ;;
    *) echo "entrypoint: LOCKDOWN_REQUIRED must be 0 or 1, got '$LOCKDOWN_REQUIRED'" >&2; exit 1 ;;
esac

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

# no_mount_below <dir> [<mount table>]: fails (and says so) when something is mounted below <dir>,
# and also when the table cannot be read: no table must never read as "no mount". Emptying <dir>
# would delete the content of that mount, and find -xdev does not prevent it: two volumes of the
# same host filesystem report the same device id. Field 5 of mountinfo is the mount point. The
# table defaults to /proc/self/mountinfo; the second argument is there so test/e2e.sh can feed
# fixtures, because the real file is always readable in CI.
no_mount_below() {
    while read -r _ _ _ _ mp _; do
        case $mp in
            "$1"/*) echo "entrypoint: $mp is a mount below $1; not emptying $1" >&2; return 1 ;;
        esac
    done <"${2:-/proc/self/mountinfo}" \
        || { echo "entrypoint: cannot read ${2:-/proc/self/mountinfo}; not emptying $1" >&2; return 1; }
    return 0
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
    # /local: both directories go to root and are closed (0700) first, so nothing below them is
    # reachable for a runner user from here on, whatever happens next. Then a mount below /local
    # stops the lockdown before anything is opened or deleted. Without DAC_OVERRIDE root only has
    # the "other" permission bits of a directory that belongs to someone else, and that includes a
    # 0700 or 0000 one; FOWNER lets chmod change any owner's mode. find opens each directory
    # (a+rwx, \; and not +, because a directory must be open before find descends into it) and
    # then deletes the tree; symlinks are not followed. 0755 is the very last step.
    if chown root:root "$secrets_dir" "$local_dir" && chmod 0700 "$secrets_dir" "$local_dir" \
        && no_mount_below "$local_dir" \
        && find "$local_dir" -mindepth 1 -type d -exec chmod a+rwx {} \; \
        && find "$local_dir" -mindepth 1 -delete \
        && chmod 0755 "$local_dir"; then
        return 0
    fi
    echo "entrypoint: lockdown failed: $secrets_dir or $local_dir could not be changed" >&2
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
