# Remote runner for Paperclip agents: Claude Code CLI behind sshd, one unix user per agent role.
# Runs read-only (--read-only --tmpfs /tmp). Needs root plus SETUID, SETGID and SYS_CHROOT; CHOWN,
# FOWNER and SETPCAP are optional and switch on the /secrets and /local lockdown (see README).
FROM node:26.15.0-trixie-slim

# The version of this image itself, not of anything inside it: a merged agent/* or Dependabot PR is
# tagged v<IMAGE_VERSION>-<N> (.github/upstream-bump.sh --current reads this line). Raise it by hand
# in a PR for a new minor or patch.
ARG IMAGE_VERSION=0.3.2

# Bump together with the version string in goss.yaml.
ARG CLAUDE_CODE_VERSION=2.1.346

# apt-get upgrade: the node image lags behind the Debian security repo.
# The openssh-server postinst generates host keys; they must not end up in the image, the keys
# come from a mounted file at runtime. The setuid bits go: nothing here needs them, and three
# users share one kernel. npm goes after the install: claude is a native binary, nothing at runtime
# needs npm, and the npm that ships with the base image carries tar, glob and minimatch versions
# with open Trivy alerts (the Dependabot bump to node 26 brings the same npm).
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && apt-get install -y --no-install-recommends ca-certificates curl git jq openssh-server tini \
    && npm install -g --omit=dev "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
    && npm cache clean --force \
    && rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx \
    && rm -f /etc/ssh/ssh_host_* \
    && find / -xdev -type f \( -perm -4000 -o -perm -2000 \) -exec chmod ug-s {} + \
    && rm -rf /var/lib/apt/lists/* /tmp/* /root/.npm

# Fixed uid/gid per user. Shadow field '*' (not '!'): no password, but key login still works.
# The homes and /workspace/<user> are mount points at runtime (the root filesystem is read-only).
# One command per line under set -e: a failing groupadd or useradd of any round breaks the build.
RUN set -eu; \
    for entry in rn-inbound:10001 rn-web:10002 rn-ops:10003; do \
        name="${entry%%:*}"; id="${entry##*:}"; \
        groupadd --gid "$id" "$name"; \
        useradd --uid "$id" --gid "$id" --create-home --home-dir "/home/$name" --shell /bin/bash --password '*' "$name"; \
        install -d -o "$name" -g "$name" -m 0700 "/workspace/$name"; \
        chmod 0700 "/home/$name"; \
    done

# /run/sshd is the privilege separation directory sshd chroots into before authentication.
# /run/ssh-host and /run/ssh-authorized are the mount points for the host key and the authorized_keys files.
RUN install -d -m 0755 /run/sshd /run/ssh-host /run/ssh-authorized

COPY sshd_config /etc/ssh/sshd_config
# --chmod: the file arrives without the executable bit when it comes through the GitHub API
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

EXPOSE 2222
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
