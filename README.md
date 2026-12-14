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
- **`linux/amd64` only.** Claude Code ships a native binary per platform and the target host is amd64.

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

## Configuration

Nothing is read from environment variables; the image is configured by its mounts. `sshd_config`:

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

Logs go to stderr (`sshd -D -e`), one line per login and refusal. `tini` is pid 1.

## Build

```
$ docker build -t visibilityspots/paperclip-runner:latest .
```

Only `linux/amd64` is built. To bump Claude Code: change `CLAUDE_CODE_VERSION` in the Dockerfile
**and** the version string in `goss.yaml`. Dependabot bumps the node base image.

## Tests

Two layers, both run by CI on a pull request:

1. `goss.yaml`, run by [dgoss](https://github.com/goss-org/goss/tree/master/extras/dgoss) with
   `--entrypoint sleep`: users, uids, groups, modes of homes and workspaces, shadow field `*`, no ssh
   host key in the image, no setuid file, the required commands, the pinned Claude version, the
   `sshd_config`, and the entrypoint refusing to start without a host key.

   ```
   $ dgoss run --entrypoint sleep visibilityspots/paperclip-runner:latest 60
   ```

2. `test/e2e.sh`: runs the real entrypoint with the production flags (`--read-only --tmpfs /tmp`,
   the three capabilities, `no-new-privileges`), a throwaway host key and throwaway client keys
   made on the spot, then logs in as each user over ssh. It checks that sshd starts, the host key
   is the mounted one, the commands are found without a login shell, `claude` has the pinned
   version, homes and workspaces are writable and private, sessions hold no capabilities, and that
   an unknown key and a key of another user are refused. The sshd settings for passwords, root and
   forwarding are read back with `sshd -T`. Last, it restarts the container three times with one
   of the capabilities removed and requires the login to fail each time. dgoss cannot do this
   itself: it copies goss into the container, which a read-only root filesystem refuses.

   ```
   $ bash test/e2e.sh visibilityspots/paperclip-runner:latest      # RUNTIME=podman to use podman
   ```

## License

Distributed under the [MIT license](https://github.com/visibilityspots/dockerfile-paperclip-runner/blob/main/LICENSE)
