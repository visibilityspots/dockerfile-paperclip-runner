#!/usr/bin/env bash
# End-to-end test of the image the way it runs in production: read-only root filesystem,
# tmpfs on /tmp, only the three measured capabilities, no-new-privileges, host key and
# authorized_keys mounted. Proves that sshd starts and that key login works for the three
# users, and that each of the three capabilities is needed (step 6). All keys are throwaway and
# live in a temp dir (host) or in volumes (container) that are removed at the end. dgoss cannot
# do this: it copies goss into the container, which a read-only root filesystem refuses.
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
    "$rt" volume rm -f "$run_id-host" "$run_id-auth" >/dev/null 2>&1 || true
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

echo
if [ "$failures" -ne 0 ]; then
    echo "$failures check(s) failed; sshd log:"
    "$rt" logs "$ctr" 2>&1 | tail -30
    exit 1
fi
echo "all checks passed"
