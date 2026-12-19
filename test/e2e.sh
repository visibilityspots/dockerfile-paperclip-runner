#!/usr/bin/env bash
# End-to-end test of the image the way it runs in production: read-only root filesystem,
# tmpfs on /tmp, only the three measured capabilities, no-new-privileges, host key and
# authorized_keys mounted. Proves that sshd starts and that key login works for the three
# users, and that each of the three capabilities is needed (step 6). Step 7 proves the optional
# lockdown of /secrets and /local (extra capabilities, which of them are dropped again, that
# a failed lockdown leaves /local closed, and that the image still starts with only the three).
# All keys are throwaway and live in a temp dir (host) or in volumes (container) that are
# removed at the end. dgoss cannot do this: it copies goss into the container, which a
# read-only root filesystem refuses.
#
# usage: test/e2e.sh <image>      (RUNTIME=podman to use podman)
set -euo pipefail

image=${1:?usage: test/e2e.sh <image>}
rt=${RUNTIME:-docker}
users=(rn-inbound rn-web rn-ops)
caps=(SETUID SETGID SYS_CHROOT)
want_claude=$(sed -n 's/^ARG CLAUDE_CODE_VERSION=//p' "$(dirname "$0")/../Dockerfile")

work=$(mktemp -d)
run_id=e2e-$$
ctr=$run_id
port=${E2E_PORT:-22222}
failures=0

cleanup() {
    "$rt" rm -vf "$ctr" >/dev/null 2>&1 || true
    "$rt" volume rm -f "$run_id-host" "$run_id-auth" "$run_id-secrets" "$run_id-local" "$run_id-vol" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

pass() { echo "ok:   $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
# check <description> <command...>: passes when the command succeeds
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi; }
# refuse <description> <command...>: passes when the command fails
refuse() { local d=$1; shift; if "$@" >/dev/null 2>&1; then fail "$d"; else pass "$d"; fi; }

# the production flags; the host key, authorized_keys and writable homes are mounts.
# The capabilities come separately (capflags), so step 6 can take them away one by one.
common=(--read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges
        -v "$run_id-host:/run/ssh-host:ro" -v "$run_id-auth:/run/ssh-authorized:ro")
for u in "${users[@]}"; do common+=(-v "/home/$u" -v "/workspace/$u"); done
capflags=()
for k in "${caps[@]}"; do capflags+=(--cap-add "$k"); done

ssh_opts=(-p "$port" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=10
          -o UserKnownHostsFile="$work/known_hosts" -o StrictHostKeyChecking=yes)
ssh_as() { local u=$1 key=$2; shift 2; ssh "${ssh_opts[@]}" -i "$key" "$u@127.0.0.1" "$@"; }

# 1. no host key mounted: the entrypoint must refuse to start, not generate one
"$rt" volume create "$run_id-host" >/dev/null
"$rt" volume create "$run_id-auth" >/dev/null
out=$("$rt" run --rm "${common[@]}" "${capflags[@]}" "$image" 2>&1) && rc=0 || rc=$?
if [ "$rc" -ne 0 ] && grep -q 'host key .* is missing' <<<"$out"; then
    pass "no host key: entrypoint exits $rc with a clear message"
else
    fail "no host key: entrypoint must fail clearly (exit $rc): $out"
fi

# 2. throwaway keys: a host key, and one client key per user (plus one that is authorized nowhere)
ssh-keygen -q -t ed25519 -N '' -f "$work/host"
for u in "${users[@]}" stranger; do ssh-keygen -q -t ed25519 -N '' -f "$work/$u"; done
{ echo "[127.0.0.1]:$port $(cut -d' ' -f1,2 "$work/host.pub")"; } >"$work/known_hosts"

# the volumes are filled by a throwaway container of the image itself (root-owned files, like a mount)
# authorized_keys: root-owned and 0644, because sshd reads it as the user who logs in
fill=(--rm --entrypoint sh -v "$run_id-host:/h" -v "$run_id-auth:/a" -e HOST_KEY="$(cat "$work/host")")
for u in "${users[@]}"; do fill+=(-e "KEY_${u//-/_}=restrict $(cat "$work/$u.pub")"); done
"$rt" run "${fill[@]}" "$image" -c '
    umask 077
    printf "%s\n" "$HOST_KEY" > /h/ssh_host_ed25519_key
    printf "%s\n" "$KEY_rn_inbound" > /a/rn-inbound
    printf "%s\n" "$KEY_rn_web" > /a/rn-web
    printf "%s\n" "$KEY_rn_ops" > /a/rn-ops
    chmod 0644 /a/*' >/dev/null

# 3. the real entrypoint, tini as pid 1
"$rt" run -d --name "$ctr" -p "127.0.0.1:$port:2222" "${common[@]}" "${capflags[@]}" "$image" >/dev/null
for _ in $(seq 1 30); do
    ssh-keyscan -p "$port" 127.0.0.1 >/dev/null 2>&1 && break
    sleep 1
done
check "sshd listens and presents the mounted host key" \
    bash -c "ssh-keyscan -p $port 127.0.0.1 2>/dev/null | cut -d' ' -f2,3 | grep -qxF \"\$(cut -d' ' -f1,2 '$work/host.pub')\""
check "pid 1 is tini" bash -c "[ \"\$($rt exec $ctr cat /proc/1/comm)\" = tini ]"
refuse "root filesystem is read-only" "$rt" exec "$ctr" touch /etc/should-not-work

# 4. key login per user
for u in "${users[@]}"; do
    out=$(ssh_as "$u" "$work/$u" '
        set -e
        echo "user=$(id -un) uid=$(id -u) gid=$(id -g)"
        echo "home=$HOME"
        for c in sh base64 tar mktemp cp node claude git curl jq; do command -v "$c" >/dev/null || echo "missing=$c"; done
        echo "claude=$(claude --version)"
        echo "caps=$(grep CapEff /proc/self/status | cut -f2)"
        d=$(mktemp -d) && echo hi | base64 | base64 -d >"$d/f" && tar -C "$d" -cf - f | tar -tf - >/dev/null && cp "$d/f" "$d/g" && echo "tmp=ok"
        touch "$HOME/.probe" && echo "home-write=ok"
        touch "/workspace/$(id -un)/.probe" && echo "workspace-write=ok"
        node -e "console.log(\"node=\" + process.version)"
    ' 2>&1) || true
    grep -q "^user=$u " <<<"$out"           && pass "$u: key login works"                || fail "$u: key login: $out"
    grep -q "^home=/home/$u\$" <<<"$out"    && pass "$u: HOME is /home/$u"               || fail "$u: HOME"
    ! grep -q '^missing=' <<<"$out"         && pass "$u: required commands on PATH (non-interactive)" || fail "$u: $(grep '^missing=' <<<"$out" | tr '\n' ' ')"
    grep -q "^claude=$want_claude " <<<"$out" && pass "$u: claude is $want_claude"      || fail "$u: claude version"
    grep -q '^caps=0000000000000000$' <<<"$out" && pass "$u: no effective capabilities" || fail "$u: capabilities"
    grep -q '^tmp=ok$' <<<"$out"            && pass "$u: base64, tar, mktemp, cp work in /tmp" || fail "$u: tmp tools"
    grep -q '^home-write=ok$' <<<"$out"     && pass "$u: home is writable"                || fail "$u: home write"
    grep -q '^workspace-write=ok$' <<<"$out" && pass "$u: /workspace/$u is writable"      || fail "$u: workspace write"
    grep -q '^node=v' <<<"$out"             && pass "$u: node runs"                      || fail "$u: node"
    for other in "${users[@]}"; do
        [ "$other" = "$u" ] && continue
        refuse "$u cannot list /home/$other" ssh_as "$u" "$work/$u" "ls /home/$other"
        refuse "$u cannot write /workspace/$other" ssh_as "$u" "$work/$u" "touch /workspace/$other/x"
    done
done

# 5. refusals. Passwords, root and forwarding are proven by the sshd -T lines below: a client
# test for them would also pass without the setting (no password is ever offered, no root key is
# mounted, and `restrict` already blocks forwarding).
refuse "a key authorized for rn-web cannot log in as rn-ops" ssh_as rn-ops "$work/rn-web" true
refuse "an unknown key cannot log in" ssh_as rn-web "$work/stranger" true
effective=$("$rt" exec "$ctr" /usr/sbin/sshd -T 2>&1 || true)
for line in 'passwordauthentication no' 'kbdinteractiveauthentication no' 'permitrootlogin no' \
            'allowusers rn-inbound' 'allowusers rn-web' 'allowusers rn-ops' 'allowtcpforwarding no' 'allowagentforwarding no' \
            'x11forwarding no' 'permittunnel no' 'authenticationmethods publickey'; do
    grep -qxF "$line" <<<"$effective" && pass "sshd -T: $line" || fail "sshd -T: $line"
done

# 6. every capability is needed: start again with one of the three removed. sshd must come up
# (its own log says so; a published port alone proves nothing, the port proxy accepts without a
# listener) and the login that works above must now be refused.
for drop in "${caps[@]}"; do
    "$rt" rm -vf "$ctr" >/dev/null
    keep=()
    for k in "${caps[@]}"; do [ "$k" = "$drop" ] || keep+=(--cap-add "$k"); done
    "$rt" run -d --name "$ctr" -p "127.0.0.1:$port:2222" "${common[@]}" "${keep[@]}" "$image" >/dev/null
    up=0
    for _ in $(seq 1 30); do
        if "$rt" logs "$ctr" 2>&1 | grep -q 'Server listening'; then up=1; break; fi
        sleep 1
    done
    if [ "$up" -eq 1 ]; then pass "without $drop: sshd is listening"; else fail "without $drop: sshd did not come up"; fi
    refuse "without $drop: key login is refused" ssh_as rn-web "$work/rn-web" true
done

# 7. lockdown of /secrets and /local before sshd starts. The orchestrator mounts both owned by
# another uid (nobody, 65534); the volumes below imitate that. Capabilities are named in capital
# letters; the three of step 6 are always present. Every start that must be refused runs under
# timeout: if the refusal breaks, sshd would run for ever and the step must turn red, not hang.
lock_mounts=(-v "$run_id-secrets:/secrets" -v "$run_id-local:/local")
vol_mount=(-v "$run_id-vol:/local/vol")     # a mount below /local
dirs_as_mounted="65534:755 65534:755 "     # <owner>:<mode> of /secrets and /local, then the entries in /local
dirs_locked="0:700 0:755 0"

# seed [hard [vol]]: fresh volumes owned by nobody. "hard" adds a directory without access for
# others (0700) and one without any access (0000), the cases that would need DAC_OVERRIDE if root
# did not own them before it touches them, and a symlink to /secrets. "vol" adds a mount on
# /local/vol with a 0600 file in a 0700 directory.
seed() {
    "$rt" rm -vf "$ctr" >/dev/null 2>&1 || true
    "$rt" volume rm -f "$run_id-secrets" "$run_id-local" "$run_id-vol" >/dev/null
    "$rt" volume create "$run_id-secrets" >/dev/null
    "$rt" volume create "$run_id-local" >/dev/null
    "$rt" volume create "$run_id-vol" >/dev/null
    local extra=()
    if [ "${2:-}" = vol ]; then extra=("${vol_mount[@]}"); fi
    "$rt" run --rm --entrypoint sh "${lock_mounts[@]}" "${extra[@]}" -e HARD="${1:-}" -e VOL="${2:-}" "$image" -c '
        echo token > /secrets/token
        mkdir -p /local/cache/deep && echo x > /local/cache/deep/file && echo x > /local/top
        if [ -n "$HARD" ]; then
            mkdir /local/private && echo x > /local/private/file && chmod 0700 /local/private
            mkdir /local/locked && echo x > /local/locked/file && chmod 0000 /local/locked
            ln -s /secrets /local/escape
        fi
        if [ -n "$VOL" ]; then
            mkdir /local/vol/private && echo x > /local/vol/private/file
            chmod 0600 /local/vol/private/file && chmod 0700 /local/vol/private
        fi
        chown -R 65534:65534 /secrets /local
        chmod 0755 /secrets /local' >/dev/null
}

# boot <extra run args and --cap-add flags...>: the real entrypoint; waits for the own log line of sshd
boot() {
    "$rt" rm -vf "$ctr" >/dev/null 2>&1 || true
    "$rt" run -d --name "$ctr" -p "127.0.0.1:$port:2222" "${common[@]}" "${capflags[@]}" "$@" "$image" >/dev/null
    local l
    for _ in $(seq 1 30); do
        l=$("$rt" logs "$ctr" 2>&1 || true)
        if grep -q 'Server listening' <<<"$l"; then return 0; fi
        sleep 1
    done
    return 1
}
has_log() { local l; l=$("$rt" logs "$ctr" 2>&1 || true); grep -qF -- "$1" <<<"$l"; }
lock_state() { "$rt" exec "$ctr" sh -c 'echo "$(stat -c %u:%a /secrets) $(stat -c %u:%a /local) $(ls -A /local | wc -l)"'; }
# the capability sets of the sshd parent (not of a session): Prm, Eff and Bnd, de-duplicated
sshd_caps() { "$rt" exec "$ctr" sh -c 'grep -E "^Cap(Prm|Eff|Bnd):" /proc/$(cat /tmp/sshd.pid)/status | cut -f2 | sort -u | tr "\n" " "'; }
# logins <description>: all three users get in with the restrict keys and hold no capabilities
logins() {
    local u o
    for u in "${users[@]}"; do
        o=$(ssh_as "$u" "$work/$u" "echo \"u=\$(id -un) caps=\$(grep CapEff /proc/self/status | cut -f2)\"" 2>&1) || true
        if [ "$o" = "u=$u caps=0000000000000000" ]; then pass "$1: $u logs in and its session holds no capabilities"; else fail "$1: $u login: $o"; fi
    done
}
# done_locked <description>: the directories are locked down, the runner users cannot enter /secrets
done_locked() {
    local s; s=$(lock_state)
    if [ "$s" = "$dirs_locked" ]; then pass "$1: /secrets is root 0700, /local is empty and root 0755"; else fail "$1: directories are '$s', want '$dirs_locked'"; fi
    has_log 'lockdown done' && pass "$1: log says lockdown done" || fail "$1: no 'lockdown done' in the log"
    refuse "$1: a runner user cannot list /secrets" ssh_as rn-web "$work/rn-web" 'ls /secrets'
}
# refused <description> <expected log text> <extra run args...>: the container must exit 1 before
# sshd listens, with the text in its output
refused() {
    local d=$1 text=$2 out rc
    shift 2
    out=$(timeout 60 "$rt" run --rm "${common[@]}" "${capflags[@]}" "$@" "$image" 2>&1) && rc=0 || rc=$?
    if [ "$rc" -eq 1 ] && grep -qF -- "$text" <<<"$out" && ! grep -q 'Server listening' <<<"$out"; then
        pass "$d: exits 1 before sshd starts"
    else
        fail "$d: exit $rc: $out"
    fi
}

# 7a. only the three capabilities (today's job spec): the image starts as before, says the
# lockdown was skipped, and leaves both directories as they were
seed
if boot "${lock_mounts[@]}"; then pass "3 caps: sshd is listening"; else fail "3 caps: sshd did not come up"; fi
has_log 'lockdown skipped: capabilities missing: CHOWN FOWNER' && pass "3 caps: log says the lockdown was skipped" || fail "3 caps: no skip line in the log"
s=$(lock_state)
if [[ $s == "$dirs_as_mounted"* && $s != *" 0" ]]; then pass "3 caps: /secrets and /local are untouched"; else fail "3 caps: directories changed: '$s'"; fi
logins "3 caps"

# 7b. the same, but the lockdown is demanded: refuse to start, never reach sshd
refused "3 caps + LOCKDOWN_REQUIRED=1" 'refusing to start' -e LOCKDOWN_REQUIRED=1 "${lock_mounts[@]}"

# 7b2. a value other than 0 or 1 is an error, not a switch that is silently off
refused "3 caps + LOCKDOWN_REQUIRED=true" 'LOCKDOWN_REQUIRED must be 0 or 1' -e LOCKDOWN_REQUIRED=true "${lock_mounts[@]}"

# 7c. the extra capabilities but no directories mounted (a plain docker run): skipped, still starts
if boot --cap-add CHOWN --cap-add FOWNER; then pass "CHOWN+FOWNER without /secrets and /local: sshd is listening"; else fail "CHOWN+FOWNER without /secrets and /local: sshd did not come up"; fi
has_log 'lockdown skipped: /secrets does not exist' && pass "CHOWN+FOWNER without /secrets: log says the lockdown was skipped" || fail "no 'does not exist' line in the log"

# 7d. CHOWN + FOWNER, no SETPCAP: the lockdown works, even with a 0700 and a 0000 directory in
# /local and a symlink to /secrets (not followed), but the extra capabilities stay with sshd
# (they cannot be dropped without SETPCAP)
seed hard
if boot "${lock_mounts[@]}" --cap-add CHOWN --cap-add FOWNER; then pass "CHOWN+FOWNER: sshd is listening"; else fail "CHOWN+FOWNER: sshd did not come up"; fi
done_locked "CHOWN+FOWNER"
has_log 'SETPCAP is not granted' && pass "CHOWN+FOWNER: log says the capabilities are kept" || fail "CHOWN+FOWNER: no SETPCAP line in the log"
c=$(sshd_caps); echo "info: CHOWN+FOWNER, sshd Prm/Eff/Bnd: $c"
[ "$c" = "00000000000400c9 " ] && pass "CHOWN+FOWNER: sshd keeps SETUID SETGID SYS_CHROOT CHOWN FOWNER (not dropped)" || fail "CHOWN+FOWNER: sshd caps '$c'"
logins "CHOWN+FOWNER"

# 7e. + SETPCAP (and LOCKDOWN_REQUIRED=1, which must not get in the way): dropped before sshd
seed hard
if boot "${lock_mounts[@]}" -e LOCKDOWN_REQUIRED=1 --cap-add CHOWN --cap-add FOWNER --cap-add SETPCAP; then pass "CHOWN+FOWNER+SETPCAP: sshd is listening"; else fail "CHOWN+FOWNER+SETPCAP: sshd did not come up"; fi
done_locked "CHOWN+FOWNER+SETPCAP"
has_log 'dropping CHOWN, DAC_OVERRIDE, FOWNER and SETPCAP' && pass "CHOWN+FOWNER+SETPCAP: log says the capabilities are dropped" || fail "CHOWN+FOWNER+SETPCAP: no drop line in the log"
c=$(sshd_caps); echo "info: CHOWN+FOWNER+SETPCAP, sshd Prm/Eff/Bnd: $c"
[ "$c" = "00000000000400c0 " ] && pass "CHOWN+FOWNER+SETPCAP: sshd is left with SETUID SETGID SYS_CHROOT" || fail "CHOWN+FOWNER+SETPCAP: sshd caps '$c'"
logins "CHOWN+FOWNER+SETPCAP"

# 7f. + DAC_OVERRIDE as well: works the same and is dropped too
seed hard
if boot "${lock_mounts[@]}" --cap-add CHOWN --cap-add FOWNER --cap-add DAC_OVERRIDE --cap-add SETPCAP; then pass "all four extra caps: sshd is listening"; else fail "all four extra caps: sshd did not come up"; fi
done_locked "all four extra caps"
c=$(sshd_caps); echo "info: all four extra caps, sshd Prm/Eff/Bnd: $c"
[ "$c" = "00000000000400c0 " ] && pass "all four extra caps: sshd is left with SETUID SETGID SYS_CHROOT" || fail "all four extra caps: sshd caps '$c'"
logins "all four extra caps"

# 7g. a mount below /local: the entrypoint finds it in the mount table and fails the lockdown
# before anything is opened or deleted. Without LOCKDOWN_REQUIRED sshd still starts, but /local
# must stay root 0700 (closed) and the content of the mount must keep its modes (it is never
# opened). The modes inside the mount are read by a throwaway container, because root without
# DAC_OVERRIDE cannot enter a 0700 directory of nobody.
seed hard vol
if boot "${lock_mounts[@]}" "${vol_mount[@]}" --cap-add CHOWN --cap-add FOWNER; then pass "mount below /local: sshd is listening"; else fail "mount below /local: sshd did not come up"; fi
has_log 'lockdown failed' && pass "mount below /local: log says the lockdown failed" || fail "mount below /local: no 'lockdown failed' in the log"
s=$("$rt" exec "$ctr" sh -c 'echo "$(stat -c %u:%a /secrets) $(stat -c %u:%a /local)"')
if [ "$s" = "0:700 0:700" ]; then pass "mount below /local: /secrets and /local are root 0700"; else fail "mount below /local: directories are '$s', want '0:700 0:700'"; fi
refuse "mount below /local: a runner user cannot list /local" ssh_as rn-web "$work/rn-web" 'ls /local'
"$rt" rm -vf "$ctr" >/dev/null
m=$("$rt" run --rm --entrypoint sh -v "$run_id-vol:/v" "$image" -c 'echo "$(stat -c %a /v/private) $(stat -c %a /v/private/file)"' 2>&1) || true
if [ "$m" = "700 600" ]; then pass "mount below /local: the content of the mount kept its modes"; else fail "mount below /local: modes inside the mount are '$m', want '700 600'"; fi

# 7h. the same state with the lockdown demanded: refuse to start
refused "mount below /local + LOCKDOWN_REQUIRED=1" 'refusing to start' -e LOCKDOWN_REQUIRED=1 "${lock_mounts[@]}" "${vol_mount[@]}" --cap-add CHOWN --cap-add FOWNER

# 7i. the mount check fails closed. /proc/self/mountinfo is always readable here, so the real path
# cannot reach an unreadable table. The function is cut out of the real entrypoint and run in a
# throwaway container against fixture tables: a mount below /local must fail it, a table without
# one (/localx is a sibling, not a child) must pass it, and a table that cannot be opened must fail
# it, not pass it as "no mount".
nm=$("$rt" run --rm --entrypoint sh "$image" -c '
    eval "$(sed -n "/^no_mount_below()/,/^}/p" /usr/local/bin/entrypoint.sh)"
    t=$(mktemp -d)
    printf "%s\n" "36 35 98:0 /root / rw - ext4 /dev/root rw" "40 36 98:0 /v /local/vol rw - ext4 /dev/root rw" >"$t/with"
    printf "%s\n" "36 35 98:0 /root / rw - ext4 /dev/root rw" "41 36 98:0 /v /localx rw - ext4 /dev/root rw" >"$t/without"
    for f in with without missing; do
        if no_mount_below /local "$t/$f" 2>/dev/null; then echo "$f=pass"; else echo "$f=fail"; fi
    done' 2>&1) || true
if [ "$nm" = "$(printf 'with=fail\nwithout=pass\nmissing=fail')" ]; then
    pass "no_mount_below: fails on a mount below /local and on an unreadable table, passes without a mount"
else
    fail "no_mount_below: got '$nm', want with=fail without=pass missing=fail"
fi

echo
if [ "$failures" -ne 0 ]; then
    echo "$failures check(s) failed; sshd log:"
    "$rt" logs "$ctr" 2>&1 | tail -30
    exit 1
fi
echo "all checks passed"
