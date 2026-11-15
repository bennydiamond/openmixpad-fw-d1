#!/bin/sh
# Entrypoint of the build image. The container runs as the host user's uid, which the image knows
# nothing about; give it a passwd entry (OpenSSH and git refuse to run without one) and a ~/.ssh.
uid="$(id -u)"
if ! getent passwd "$uid" >/dev/null 2>&1; then
	echo "dev:x:$uid:$(id -g):dev:${HOME:-/home/dev}:/bin/bash" >> /etc/passwd
fi
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
exec "$@"
