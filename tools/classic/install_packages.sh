#!/usr/bin/env bash
# Install everything CMaNGOS Classic needs on a fresh Debian 13 (trixie): the build tools and
# libraries, and MySQL 8.4 LTS from Oracle's APT repository (Debian 13 itself only packages MariaDB).
#
# Run as root, from a login shell (`su -`, not plain `su`: plain su keeps your user's PATH, which has
# no /usr/sbin, and dpkg then stops with "'ldconfig' not found in PATH"):
#
#   su -
#   MYSQL_ROOT_PASS='choose-a-root-password' /path/to/install_packages.sh
#
# MYSQL_ROOT_PASS is the password for MySQL's root account. It is only used when mysql-server is
# installed for the first time; leave it out and apt asks for it.
#
# Also writes /etc/mysql/mysql.conf.d/cmangos.cnf (big packets, utf8) and restarts MySQL. Safe to run
# again: apt skips what is installed and the .cnf is rewritten with the same values.
set -euo pipefail

# Check https://dev.mysql.com/downloads/repo/apt/ for the newest version of the repository package.
MYSQL_APT_CONFIG=${MYSQL_APT_CONFIG:-mysql-apt-config_0.8.36-1_all.deb}

[ "$(id -u)" = 0 ] || { echo "error: run this as root (su -)" >&2; exit 1; }
command -v ldconfig >/dev/null || {
    echo "error: ldconfig is not in PATH; become root with 'su -' (with the dash), not plain 'su'" >&2
    exit 1
}
. /etc/os-release
[ "${VERSION_CODENAME:-}" = trixie ] || echo "warning: this script is written for Debian 13 (trixie), this is ${PRETTY_NAME:-unknown}" >&2

export DEBIAN_FRONTEND=noninteractive
apt-get update
# Boost: the five components mangos-classic's CMakeLists.txt asks for (program_options thread
# regex serialization filesystem); libboost-all-dev works too but pulls in about 1 GB.
apt-get install -y git cmake make gcc g++ tmux wget gnupg lsb-release ca-certificates \
    gzip xz-utils unzip \
    libssl-dev libbz2-dev zlib1g-dev \
    libboost-dev libboost-program-options-dev libboost-thread-dev libboost-regex-dev \
    libboost-serialization-dev libboost-filesystem-dev

# MySQL 8.4 LTS from Oracle. The repository package asks which series to use unless it is
# preseeded; mysql-8.4-lts is the one we run on our other servers.
if ! apt-cache policy 2>/dev/null | grep -q repo.mysql.com; then
    echo "mysql-apt-config mysql-apt-config/select-server select mysql-8.4-lts" | debconf-set-selections
    wget -q "https://dev.mysql.com/get/$MYSQL_APT_CONFIG" -O /tmp/mysql-apt-config_all.deb
    dpkg -i /tmp/mysql-apt-config_all.deb
    rm -f /tmp/mysql-apt-config_all.deb
    apt-get update
fi
if [ -n "${MYSQL_ROOT_PASS:-}" ]; then
    echo "mysql-community-server mysql-community-server/root-pass password $MYSQL_ROOT_PASS" | debconf-set-selections
    echo "mysql-community-server mysql-community-server/re-root-pass password $MYSQL_ROOT_PASS" | debconf-set-selections
else
    unset DEBIAN_FRONTEND   # let mysql-server ask for the root password
fi
apt-get install -y mysql-server libmysqlclient-dev
export DEBIAN_FRONTEND=noninteractive

# Server settings for the big world import. Same values as our BFA and WotLK servers, except the
# character set: CMaNGOS creates its databases as utf8 (utf8mb3) itself, so the server default is
# left alone.
mkdir -p /etc/mysql/mysql.conf.d
cat > /etc/mysql/mysql.conf.d/cmangos.cnf <<'EOF'
[mysqld]
max_allowed_packet = 1G
wait_timeout       = 28800
EOF
if [ -d /run/systemd/system ]; then
    systemctl restart mysql
else
    service mysql restart || true   # containers without systemd
fi

echo
echo "Done: $(mysql --version)"
echo "Next, as your normal user (exit this root shell first): install_classic.sh"
