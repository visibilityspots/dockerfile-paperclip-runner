# Paperclip runner

[![trivy](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/trivy.yml/badge.svg)](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/trivy.yml)
[![docker-hub-description](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/docker-hub-description.yml/badge.svg)](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/docker-hub-description.yml)
[![build status](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/main.yml/badge.svg)](https://github.com/visibilityspots/dockerfile-paperclip-runner/actions/workflows/main.yml)
[![gitHub release](https://img.shields.io/github/v/release/visibilityspots/dockerfile-paperclip-runner)](https://github.com/visibilityspots/dockerfile-paperclip-runner/releases)
[![docker image size](https://img.shields.io/docker/image-size/visibilityspots/paperclip-runner/latest)](https://hub.docker.com/r/visibilityspots/paperclip-runner)
[![docker pulls](https://img.shields.io/docker/pulls/visibilityspots/paperclip-runner.svg)](https://hub.docker.com/r/visibilityspots/paperclip-runner/)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](https://opensource.org/licenses/MIT)

A remote for [Paperclip](https://github.com/paperclipai/paperclip) agents over ssh: sshd, the
[Claude Code](https://github.com/anthropics/claude-code) CLI, `node`, `git` and the small tools
Paperclip expects on a remote, in an image that holds no Paperclip code and no secrets. Each agent
role gets its own unix user, so the roles share a container but not their home, their workspace or
their Claude login.

The image guarantees:

- **No key material inside.** The host key and the `authorized_keys` files are mounted at runtime.
  A missing host key stops the container with a clear message; there is no fallback that
  generates one (a key that changes per start breaks every client).
- **Runs with a read-only root filesystem** and a tmpfs on `/tmp` (tested, see
  [Tests](#tests)).
- **Key login only.** No passwords, no root login, no forwarding of any kind.
- **Claude runs as the runner user, never as root**, with no capabilities at all.
- **`/secrets` and `/local` can be locked before sshd starts** (optional, needs two more
  capabilities, see [Lockdown](#optional-lockdown-of-secrets-and-local)). Without them the image
  starts as it always did.
- **Multi-arch: `linux/amd64` and `linux/arm64`.** Claude Code ships a native binary per platform.

## Run

```
$ docker run -d --name paperclip-runner \
    --read-only --tmpfs /tmp \
    --cap-drop ALL --cap-add SETUID --cap-add SETGID --cap-add SYS_CHROOT \
    --security-opt no-new-privileges \
    -p 2222:2222 \
    -v <host-key-dir>:/run/ssh-host:ro \
    -v <authorized-keys-dir>:/run/ssh-authorized:ro \
    -v <home-volume-inbound>:/home/rn-inbound -v <workspace-volume-inbound>:/workspace/rn-inbound \
    -v <home-volume-web>:/home/rn-web         -v <workspace-volume-web>:/workspace/rn-web \
    -v <home-volume-ops>:/home/rn-ops         -v <workspace-volume-ops>:/workspace/rn-ops \
    visibilityspots/paperclip-runner:latest
```

Mounts (everything else is read-only):

| Path | Content | Requirements |
|---|---|---|
| `/run/ssh-host/ssh_host_ed25519_key` | the sshd host key | owned by root, mode `0600`; required, the container exits 1 without it |
| `/run/ssh-authorized/<user>` | one `authorized_keys` file per user | readable by that user, because sshd reads it after dropping root, and not writable by group or others (sshd `StrictModes`): owned by root with mode `0644`, or by the user with `0600`. Not root with `0600`: every login of that user is then refused. The directory is traversable by the user (`0755`) and not group- or world-writable. Every line starts with `restrict` |
| `/home/<user>` | `$HOME` of the user (Claude keeps its login and settings here) | owned by the user, mode `0700` |
| `/workspace/<user>` | the path to use as `remoteWorkspacePath` for that user | owned by the user, mode `0700` |
| `/tmp` | tmpfs | writable by everyone, as usual |

A volume created from this image (a docker volume, or an anonymous `-v /home/rn-web`) inherits the
right owner and mode from the image. Host directories and orchestrator volumes need the uid and
mode set by hand. Do not mount over `/run` itself: `/run/sshd` (the privilege separation directory)
lives in the image.

An `authorized_keys` line looks like this (keys are never part of this repo):

```
restrict ssh-ed25519 AAAA... paperclip-rn-web
```

`restrict` switches off pty allocation, forwarding and `~/.ssh/rc` for that key, next to what the
sshd config already forbids.

### Users

| User | uid/gid | Home | Workspace |
|---|---|---|---|
| `rn-inbound` | 10001 | `/home/rn-inbound` | `/workspace/rn-inbound` |
| `rn-web` | 10002 | `/home/rn-web` | `/workspace/rn-web` |
| `rn-ops` | 10003 | `/home/rn-ops` | `/workspace/rn-ops` |

No password (shadow field `*`, not `!`, which would lock key login too), shell `/bin/bash`, home and
workspace `0700`. A runner user can read neither the home nor the workspace of another.

### What Paperclip needs on the remote

Present and executable for every runner user, also in a non-interactive ssh session (PATH
`/usr/local/bin:/usr/bin:/bin`): `sh`, `base64`, `tar`, `mktemp`, `cp`, `node`, `claude`, `git`;
also `curl`, `jq` and `tini`. `node` is there for the Paperclip bridge
(`paperclip-bridge-server.mjs`), which Paperclip brings itself. The Claude Code version is pinned
(`CLAUDE_CODE_VERSION` in the Dockerfile and the matching string in `goss.yaml`).

`npm` and `npx` are not in the image: the Dockerfile removes them after the Claude Code install,
because the npm of the base image brings tar, glob and minimatch versions with open CVEs.

## Capabilities: why sshd runs as root

sshd cannot switch to another uid without root, and one process cannot serve three uids as a
non-root user. The image therefore starts sshd as root, with the minimum of capabilities that CI
proves and everything else dropped:

| Capability | Why | Without it |
|---|---|---|
| `SETUID` | switch to the runner user after login | sshd starts, the login is refused |
| `SETGID` | set gid and supplementary groups of that user | sshd starts, the login is refused |
| `SYS_CHROOT` | the pre-authentication child chroots into `/run/sshd` | sshd starts, the login is refused |

The last column is checked on every CI run (`test/e2e.sh`, step 6): the container starts with
`--cap-drop ALL` plus these three and logs in; it is then started again three times with one of the
three removed, and each time sshd comes up but the login is refused. The same run shows that
`CHOWN`, `DAC_OVERRIDE` and `NET_BIND_SERVICE` (port 2222) are not needed (there is no PAM:
`UsePAM no`). The one exception: a login that allocates a pty (an `authorized_keys` line without
`restrict`, or `ssh -t`) also needs `CHOWN`, because sshd hands the tty to the user; the image
does not ask for it.

What this buys and costs:

- Only the sshd parent process holds these capabilities. The processes of a session (a shell,
  `claude`, `node`) run as the runner user with an empty capability set; `no-new-privileges` and
  the removal of every setuid/setgid binary from the image keep it that way.
- The three users share one kernel, one pid namespace and `/tmp`. They are separated by file
  permissions, not by a sandbox: one runner user can see the processes of another (not their
  environment or files), and can fill `/tmp`.
- OpenSSH 9.8 and later (this image has 10.x) penalises failed logins per source address: from
  about 15 s of accumulated penalty sshd refuses every new connection from that address, for up
  to 10 minutes (`PerSourcePenalties`). The three roles connect from the same address, so one role
  with a wrong key that retries quickly can lock out the other two for a while. Fix the key; do
  not switch the penalties off, they are also the brake on guessing. (From the OpenSSH
  documentation, not measured here.)

**Could sshd run without root?** Technically yes: one sshd per user, each started as that user on
its own port, with its own host key (a non-root sshd can only log in its own user and must be able
to read the host key). It is not smaller, though. A container has one uid, so something with
`SETUID`/`SETGID` still has to start the three sshd processes and stay around as their parent, and
the result needs three ports, three host keys and a small supervisor in the entrypoint. The
single root sshd with three capabilities is the smaller option. The alternative stays open for the
day a third party must not run as root at all, even for authentication.

## Optional lockdown of `/secrets` and `/local`

An orchestrator can mount two directories into the container that belong to another uid (the
usual `nobody`): `/secrets` (task secrets and sockets) and `/local`. Everything in the container
that runs as a runner user could read or write them. Between a restart of only this container and
the moment a separate hardening step has run, that is a window of about a second. The entrypoint
closes it itself, **before sshd is started**:

1. `/secrets` and `/local` become `root:root` mode `0700`, so nothing below them is reachable for a
   runner user from here on. Only the directory `/secrets` itself is changed; its content (tokens,
   sockets) is not touched.
2. If something is mounted below `/local`, the lockdown stops here (see below). Otherwise the
   directories below `/local` are opened (`a+rwx`, one by one, top-down) and `/local` is emptied.
   The directory stays, it may be a mount itself.
3. `/local` becomes mode `0755`, the last step.
4. Only then sshd is executed.

It needs capabilities the image does not have by default:

| Capability | Why | Without it |
|---|---|---|
| `CHOWN` | give `/secrets` and `/local` to root | lockdown skipped |
| `FOWNER` | `chmod` on directories that belong to another uid, including a `0700` or `0000` one in `/local`, so root can enter and empty them | lockdown skipped |
| `SETPCAP` (optional) | remove the capabilities above from the bounding set before sshd is executed | sshd keeps `CHOWN` and `FOWNER` for its whole life |
| `DAC_OVERRIDE` | not needed: `/local` belongs to root before anything below it is touched, and `FOWNER` lets `chmod` open each directory below it before `find` descends into it (checked in `test/e2e.sh`, step 7, with a `0700` and a `0000` directory) | n/a |

With `SETPCAP`, sshd is executed with `setpriv` (util-linux, already in the image) with `CHOWN`,
`DAC_OVERRIDE`, `FOWNER` and `SETPCAP` removed from the bounding set. Lowering only the effective
set would not help: root gets every bounding-set capability back at `exec`. After a successful
lockdown the result is the same as without lockdown: sshd holds `SETUID`, `SETGID` and `SYS_CHROOT`
and nothing else, the sessions of the runner users still hold none, and key login with `restrict`
keys works for all three users. When the lockdown is skipped or fails, nothing is dropped: sshd keeps
what it was started with, including `CHOWN`, `FOWNER` and `SETPCAP`.

Because `CHOWN` is gone after the drop, a login that allocates a pty (a key without `restrict`, or
`ssh -t`) is not possible then; see [Capabilities](#capabilities-why-sshd-runs-as-root). The
runner uses `restrict` keys.

**Compatibility.** With only `SETUID`, `SETGID` and `SYS_CHROOT` the image starts exactly as before
and writes one line to stderr:

```
entrypoint: lockdown skipped: capabilities missing: CHOWN FOWNER; /secrets and /local stay as mounted
```

When the capabilities are there but `/secrets` or `/local` does not exist (a plain `docker run`),
the line is `entrypoint: lockdown skipped: /secrets does not exist` (or `/local`). A bump of the
image therefore never breaks a deployment that has not been given the extra capabilities.

**When the lockdown fails.** If a command of the lockdown fails, the entrypoint logs
`lockdown failed` and starts sshd anyway (unless `LOCKDOWN_REQUIRED=1`). If the first step itself
fails (a read-only `/local`, say), `chown` or `chmod` may have changed only some of the two
directories, and none of them is guaranteed closed. From the second step on the order makes a
failure safe: `/secrets` and `/local` are already root `0700` before anything is opened, and
`/local` is only opened to `0755` after it was emptied. The known case is a mount below `/local`
(a volume on `/local/cache`, say). Emptying `/local` would delete the content of that mount, and
`find -xdev` does not prevent it (two volumes of the same host filesystem report the same device
id), so the entrypoint reads `/proc/self/mountinfo` and stops before anything below `/local` is
opened or deleted. If that table cannot be read, the lockdown fails as well, never as "no mount".
The content of the mount is not touched, and `/local` stays `0700` and root's, so a runner user
cannot reach it. Do not mount anything below `/local` if you want the lockdown to succeed.

**Fail closed.** Set `LOCKDOWN_REQUIRED=1` to make the container exit 1 (`refusing to start`)
whenever the lockdown did not happen, for whatever reason. The default is off, because a missing
capability in a job spec should not take the runner down. Turn it on once the capabilities are in
place and a silent downgrade would be worse than no runner. Only `0` and `1` are valid; any other
value (`true`, `yes`) makes the container exit 1 with a message, so a typo cannot switch it off
unnoticed.

## Configuration

The image is configured by its mounts, and by one optional environment variable. `sshd_config`:

| Setting | Value |
|---|---|
| `Port` | `2222` |
| `HostKey` | `/run/ssh-host/ssh_host_ed25519_key` |
| `AuthorizedKeysFile` | `/run/ssh-authorized/%u` |
| `AllowUsers` | `rn-inbound rn-web rn-ops` |
| `PermitRootLogin`, `PasswordAuthentication`, `KbdInteractiveAuthentication` | `no` |
| `AuthenticationMethods` | `publickey` |
| `DisableForwarding`, `AllowTcpForwarding`, `AllowAgentForwarding`, `X11Forwarding`, `PermitTunnel` | off |
| `PidFile` | `/tmp/sshd.pid` |

| Environment variable | Default | Effect |
|---|---|---|
| `LOCKDOWN_REQUIRED` | unset (`0`) | `1`: exit 1 when the [lockdown](#optional-lockdown-of-secrets-and-local) did not happen. Any other value than `0` or `1`: exit 1 |

Logs go to stderr (`sshd -D -e`), one line per login and refusal. `tini` is pid 1.

## Build

```
$ docker build -t visibilityspots/paperclip-runner:latest .
```

Built for `linux/amd64` and `linux/arm64`. To bump Claude Code: change `CLAUDE_CODE_VERSION` in the Dockerfile
**and** the version string in `goss.yaml`. Dependabot bumps the node base image.

## Tests

Two layers, both run by CI on a pull request:

1. `goss.yaml`, run by [dgoss](https://github.com/goss-org/goss/tree/master/extras/dgoss) with
   `--entrypoint sleep`: users, uids, groups, modes of homes and workspaces, shadow field `*`, no ssh
   host key in the image, no setuid file, no npm or npx, the required commands, `setpriv`, the pinned Claude
   version, the `sshd_config`, and the entrypoint refusing to start without a host key.

   ```
   $ dgoss run --entrypoint sleep visibilityspots/paperclip-runner:latest 60
   ```

2. `test/e2e.sh`: runs the real entrypoint with the production flags (`--read-only --tmpfs /tmp`,
   the three capabilities, `no-new-privileges`), a throwaway host key and throwaway client keys
   made on the spot, then logs in as each user over ssh. It checks that sshd starts, the host key
   is the mounted one, the commands are found without a login shell, `claude` has the pinned
   version, homes and workspaces are writable and private, sessions hold no capabilities, and that
   an unknown key and a key of another user are refused. The sshd settings for passwords, root and
   forwarding are read back with `sshd -T`. Step 6 restarts the container three times with one
   of the capabilities removed and requires the login to fail each time. Step 7 mounts volumes
   owned by uid 65534 on `/secrets` and `/local` and starts the image with only the three
   capabilities (skip line, directories untouched, login works), with `LOCKDOWN_REQUIRED=1`
   (refuses) and `LOCKDOWN_REQUIRED=true` (refuses), without the directories (skip line), and with
   `CHOWN`+`FOWNER`, with `SETPCAP` added and with `DAC_OVERRIDE` added: directories locked (also
   with a `0700` and a `0000` directory and a symlink to `/secrets` in `/local`), the capability
   sets of the sshd parent read from `/proc`, and all three users logging in. A start with a
   volume mounted below `/local` makes the lockdown fail: `/local` must stay root `0700`, the content
   of the mount must keep its modes, and with `LOCKDOWN_REQUIRED=1` the container must exit 1. The
   last check cuts the mount check out of the entrypoint and runs it against fixture mount tables,
   because the real one is always readable: a mount below `/local` and a table that cannot be opened
   must both fail it. The starts that must be refused run under `timeout`. dgoss cannot do this
   itself: it copies goss into the container, which a read-only root filesystem refuses.

   ```
   $ bash test/e2e.sh visibilityspots/paperclip-runner:latest      # RUNTIME=podman to use podman
   ```

## License

Distributed under the [MIT license](https://github.com/visibilityspots/dockerfile-paperclip-runner/blob/main/LICENSE)
