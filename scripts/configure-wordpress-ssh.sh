#!/usr/bin/env bash
set -euo pipefail

site="${1:?Missing site number}"

case "$site" in
  1|2|3|4) ;;
  *) echo "Invalid site number" >&2; exit 1 ;;
esac

test "$(hostname -s)" = "wp-client${site}"

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8

if ! dpkg-query -W -f='${Status}' openssh-server 2>/dev/null |
     grep -Fq 'install ok installed'; then
  apt-get update -qq
  apt-get install -y openssh-server
fi

for role in ops audit; do
  username="wp${site}${role}"
  keyfile="/root/sdi_wp_${role}.pub"

  test -s "$keyfile"
  ssh-keygen -lf "$keyfile" >/dev/null

  if ! id "$username" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$username"
  fi

  home="$(getent passwd "$username" | cut -d: -f6)"
  test "$home" = "/home/$username"

  install -d -m 700 -o "$username" -g "$username" \
    "$home/.ssh"

  auth="$home/.ssh/authorized_keys"
  touch "$auth"

  key="$(cat "$keyfile")"

  if ! grep -Fxq "$key" "$auth"; then
    printf '%s\n' "$key" >> "$auth"
  fi

  chown "$username:$username" "$auth"
  chmod 600 "$auth"

  echo "SSH ACCOUNT PASS: $username"
done

/usr/sbin/sshd -t
systemctl enable --now ssh
systemctl is-active --quiet ssh

echo "SSH SERVICE PASS"
