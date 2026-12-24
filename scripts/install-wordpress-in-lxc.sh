#!/usr/bin/env bash
set -euo pipefail

IP="${1:?Missing IP}"
SITE="${2:?Missing site name}"
export DEBIAN_FRONTEND=noninteractive

echo "=== INSTALLING WEB STACK: $SITE ==="

apt-get update -qq
apt-get install -y -qq \
  apache2 mariadb-server libapache2-mod-php \
  php-cli php-mysql php-curl php-gd php-xml \
  php-mbstring php-zip curl ca-certificates openssl

systemctl enable --now apache2 mariadb

echo "=== PREPARING WORDPRESS ==="

if [[ ! -x /usr/local/bin/wp ]]; then
  curl -fsSL \
    https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
    -o /usr/local/bin/wp
  chmod 0755 /usr/local/bin/wp
fi

php /usr/local/bin/wp --info >/dev/null

# Generate unique credentials, stored only inside this guest.
if [[ ! -s /root/sdi-wordpress.env ]]; then
  umask 077
  printf 'DBPASS=%s\nADMINPASS=%s\n' \
    "$(openssl rand -hex 24)" \
    "$(openssl rand -hex 24)" \
    > /root/sdi-wordpress.env
fi

source /root/sdi-wordpress.env

mariadb <<SQL
CREATE DATABASE IF NOT EXISTS wordpress;
CREATE USER IF NOT EXISTS 'wordpress'@'localhost'
  IDENTIFIED BY '${DBPASS}';
ALTER USER 'wordpress'@'localhost'
  IDENTIFIED BY '${DBPASS}';
GRANT ALL PRIVILEGES ON wordpress.*
  TO 'wordpress'@'localhost';
FLUSH PRIVILEGES;
SQL

# Do not overwrite an unrelated existing site.
if [[ -f /var/www/html/index.php &&
      ! -f /var/www/html/wp-load.php ]]; then
  echo "Existing non-WordPress site detected; stopping."
  exit 1
fi

rm -f /var/www/html/index.html
chown -R www-data:www-data /var/www/html

if [[ ! -f /var/www/html/wp-load.php ]]; then
  runuser -u www-data -- /usr/local/bin/wp core download \
    --path=/var/www/html
fi

if [[ ! -f /var/www/html/wp-config.php ]]; then
  runuser -u www-data -- /usr/local/bin/wp config create \
    --path=/var/www/html \
    --dbname=wordpress \
    --dbuser=wordpress \
    --dbpass="$DBPASS" \
    --dbhost=localhost
fi

chmod 0640 /var/www/html/wp-config.php

if ! runuser -u www-data -- /usr/local/bin/wp core is-installed \
    --path=/var/www/html --quiet; then

  runuser -u www-data -- /usr/local/bin/wp core install \
    --path=/var/www/html \
    --url="http://${IP}" \
    --title="$SITE" \
    --admin_user=wpadmin \
    --admin_password="$ADMINPASS" \
    --admin_email=admin@example.invalid \
    --skip-email
fi

echo "=== VERIFYING WORDPRESS ==="

runuser -u www-data -- /usr/local/bin/wp core is-installed \
  --path=/var/www/html

systemctl is-active --quiet apache2
systemctl is-active --quiet mariadb

curl -fsS --max-time 15 -o /dev/null \
  "http://${IP}/"

echo "WORDPRESS PASS: $SITE ($IP)"
