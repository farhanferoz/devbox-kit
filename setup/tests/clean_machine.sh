#!/usr/bin/env bash
# setup/tests/clean_machine.sh: run setup.sh on a fresh Ubuntu 24.04 with nothing on it, as an ordinary user over ssh.
#
#   ./clean_machine.sh [claude|codex|antigravity]     about a minute; needs Docker and a network
#
# Installs the assistant from its maker and stops where a person signs in, so exit code 3 with only WAIT lines left is
# the pass. To go further by hand, keep the machine (KEEP=1) and log in with the ssh command it prints. The machine is
# a container with systemd, which needs AppArmor's container profile and seccomp's cgroup limit lifted for itself.
set -euo pipefail
ASSISTANT="${1:-claude}"; NAME="devbox-kit-clean-$$"
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
cleanup() {
    [ -n "${KEEP:-}" ] && return
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    rm -f "${WORK:?}/key" "${WORK:?}/key.pub"; rmdir "$WORK"
}
trap cleanup EXIT

docker build -q -t devbox-kit-clean - >/dev/null <<'D'
FROM ubuntu:24.04
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
      systemd systemd-sysv dbus dbus-user-session libpam-systemd polkitd openssh-server sudo curl ca-certificates git procps \
    && rm -rf /var/lib/apt/lists/* && useradd -m -s /bin/bash ada && install -d -m 700 -o ada -g ada /home/ada/.ssh && systemctl enable ssh
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
D
ssh-keygen -q -t ed25519 -N '' -f "$WORK/key"
docker run -d --name "$NAME" --label lifecycle=ephemeral --hostname cleanbox --memory 4g --cgroupns=private --tmpfs /run --tmpfs /run/lock \
    -p 127.0.0.1::22 -e container=docker --security-opt writable-cgroups=true --security-opt apparmor=unconfined --cap-add SYS_ADMIN devbox-kit-clean >/dev/null
docker exec -i "$NAME" sh -c 'cat > /home/ada/.ssh/authorized_keys && chown ada:ada /home/ada/.ssh/authorized_keys && chmod 600 /home/ada/.ssh/authorized_keys' < "$WORK/key.pub"
PORT="$(docker port "$NAME" 22/tcp | head -n 1 | sed 's/.*://')"
SSH=(ssh -i "$WORK/key" -p "$PORT" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR ada@127.0.0.1)
for _ in $(seq 40); do "${SSH[@]}" true 2>/dev/null && break; sleep 0.5; done
tar -C "$KIT" --exclude=__pycache__ -cf - setup session | "${SSH[@]}" 'mkdir -p dev/devbox-kit && tar -C dev/devbox-kit -xf -'
[ -z "${KEEP:-}" ] || echo "log in with: ${SSH[*]}"

out="$("${SSH[@]}" "dev/devbox-kit/setup/setup.sh install --assistant $ASSISTANT; echo \"exit \$?\"" | tee /dev/stderr)"
[[ "$out" != *$'\nFAIL'* && "$out" == *"exit 3" ]] || { echo "[ERROR] expected exit 3 with no FAIL line" >&2; exit 1; }
# shellcheck disable=SC2016  # expands on the clean machine
"${SSH[@]}" 'export PATH="$HOME/.local/bin:$PATH"; shpool list >/dev/null' && echo "clean machine: set up to the sign-in"
