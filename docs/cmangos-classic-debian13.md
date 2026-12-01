# Building CMaNGOS Classic on Debian 13

Core: <https://github.com/cmangos/mangos-classic>, branch `master` (GPL-2.0, World of Warcraft 1.12.1,
client build 5875). World database: <https://github.com/cmangos/classic-db> (GPL-3.0).

This guide builds the core natively on a fresh Debian 13 (trixie) VM, creates and fills its four
databases, prepares client data and starts the servers. It follows upstream's
[installation instructions](https://github.com/cmangos/issues/wiki/Installation-Instructions) and
classic-db's `InstallFullDB.sh`, adapted where Debian 13 differs. The layout follows our
[WotLK guide](https://github.com/xxciv/zrwotlk/blob/main/docs/trinitycore-335-debian13.md) and
[BFA guide](https://github.com/xxciv/zrbfacore/blob/main/docs/bfa-havencore-debian13.md).

Two scripts in this repository do the work; each step below says which one and shows the commands it
runs, so you can also do it by hand:

```sh
su -                                                       # root, with the dash
MYSQL_ROOT_PASS='mysql-root-password' ~you/zrclassic/tools/classic/install_packages.sh   # steps 1-2
exit
export MYSQL_ROOT_PASS='mysql-root-password' DB_PASS='choose-a-password' REALM_ADDRESS=192.168.x.x
~/zrclassic/tools/classic/install_classic.sh               # steps 3-5 and 7
~/zrclassic/tools/classic/install_classic.sh extract ~/wow-1121-client   # step 6
```

**Where Debian 13 differs from upstream's pages**

| Upstream says | On Debian 13 |
|---|---|
| `apt-get install ... libmysql++-dev mysql-server` (or `default-libmysqlclient-dev`) | Debian 13 only packages MariaDB. `mysql-server` and `libmysqlclient-dev` exist only after Oracle's MySQL APT repository is installed (step 2). The core also builds against MariaDB, but our other servers run MySQL 8.4, so this guide uses it too. |
| `apt-get install ... libboost-all-dev` | Works (Boost 1.83), but pulls in about 1 GB. The core asks for five Boost components (`program_options thread regex serialization filesystem`), so step 1 installs just those. |
| "use `sudo`" | Debian 13 has no `sudo` unless you installed it. Become root with **`su -`** (with the dash). Plain `su` keeps your user's `PATH`, which has no `/usr/sbin`, so `dpkg` stops with `'ldconfig' not found in PATH`. |
| CMake 3.16, a C++20 compiler (GCC 10+ or Clang 12+), Boost 1.70, OpenSSL 3.0 | Debian 13 has CMake 3.31.6, GCC 14.2, Boost 1.83, OpenSSL 3.5. MySQL 8.4 LTS comes from Oracle. |
| `cmake .. -DCMAKE_INSTALL_PREFIX=\../run`, `classic-db` cloned next to the core | Same, kept under one folder: `~/classic/source`, `~/classic/source/build`, `~/classic/classic-db`, `~/classic/server`. |
| Run `InstallFullDB.sh` and answer its menu | `install_classic.sh` writes its `InstallFullDB.config` and runs its unattended mode (`-InstallAll`). The menu still works for later maintenance (backups, realm list). |

**What was verified, and how.** The scripts ran on 2026-12-01 against mangos-classic `fd2ce68` and
classic-db `04bc476`, up to the point where a client is needed; step 11 has the details and what is
still untested.

## 0. VM sizing

| | Minimum | Comfortable |
|---|---|---|
| CPU | 2 cores | 4 cores or more |
| RAM | 4 GB (2 GB plus 2 GB swap) | 8 GB |
| Disk | 20 GB | 40 GB (source + build + databases + extracted client data) |

Below 2 GB RAM plus swap the compiler gets killed (`c++: internal compiler error: Killed (program
cc1plus)`); build with fewer jobs (`JOBS=1`) or add swap. The Classic core is the smallest of our three,
and its client data (with movement maps) is about 2 GB.

## 1. Build tools and libraries

`install_packages.sh` does steps 1 and 2. Upstream says not to build or run the server as root;
packages are the exception. As root (`su -`):

```sh
apt-get update
apt-get install -y git cmake make gcc g++ tmux wget gnupg lsb-release ca-certificates \
  gzip xz-utils unzip \
  libssl-dev libbz2-dev zlib1g-dev \
  libboost-dev libboost-program-options-dev libboost-thread-dev libboost-regex-dev \
  libboost-serialization-dev libboost-filesystem-dev
```

`gzip` is what `InstallFullDB.sh` uses to unpack the world dump. GCC 14 is Debian 13's default
compiler and builds the core as it is; Clang 19 (`apt-get install clang`, then `CC=clang CXX=clang++`
for the build) works as well.

## 2. MySQL 8.4 LTS (not MariaDB)

Still as root:

```sh
echo "mysql-apt-config mysql-apt-config/select-server select mysql-8.4-lts" | debconf-set-selections
wget https://dev.mysql.com/get/mysql-apt-config_0.8.36-1_all.deb -O /tmp/mysql-apt-config_all.deb
DEBIAN_FRONTEND=noninteractive dpkg -i /tmp/mysql-apt-config_all.deb
apt-get update
apt-get install -y mysql-server libmysqlclient-dev
```

For the newest `mysql-apt-config` version, check <https://dev.mysql.com/downloads/repo/apt/>
(`MYSQL_APT_CONFIG=mysql-apt-config_<version>_all.deb` tells the script). `apt-get update` should now
list a `repo.mysql.com` line; if it doesn't, the `dpkg` step failed, usually because of a plain `su`.
The `mysql-server` install asks for a MySQL root password unless the script was given
`MYSQL_ROOT_PASS`; remember it, step 5 needs it.

Server settings for the world import:

```sh
tee /etc/mysql/mysql.conf.d/cmangos.cnf <<'EOF'
[mysqld]
max_allowed_packet = 1G
wait_timeout       = 28800
EOF
systemctl restart mysql
exit   # back to your normal user
```

Unlike our BFA and WotLK servers, no `character-set-server` line: CMaNGOS creates its databases as
`utf8` itself, and its dumps are written for that.

### Optional: MySQL access from another PC

As on the WotLK server: `echo "bind-address = 0.0.0.0" >> /etc/mysql/mysql.conf.d/cmangos.cnf`,
restart MySQL, then after step 5 an account for that PC's address only, with rights on the four
databases:

```sh
mysql -u root -p -e "CREATE USER 'mangos'@'192.168.4.127' IDENTIFIED BY 'a-strong-password';
  GRANT ALL PRIVILEGES ON classicmangos.* TO 'mangos'@'192.168.4.127';
  GRANT ALL PRIVILEGES ON classiccharacters.* TO 'mangos'@'192.168.4.127';
  GRANT ALL PRIVILEGES ON classicrealmd.* TO 'mangos'@'192.168.4.127';
  GRANT ALL PRIVILEGES ON classiclogs.* TO 'mangos'@'192.168.4.127';"
```

## 3. Source

As your normal user, not root. Get this repository first (it has the scripts):

```sh
git clone https://github.com/xxciv/zrclassic.git ~/zrclassic
~/zrclassic/tools/classic/install_classic.sh source
```

which runs:

```sh
mkdir -p ~/classic && cd ~/classic
git clone -b master https://github.com/cmangos/mangos-classic.git source
git clone https://github.com/cmangos/classic-db.git classic-db
```

Run again, the stage pulls both (fast-forward only) unless the core has local changes, such as our
patches; then it leaves it as it is. `CORE_COMMIT=<sha>` and `DB_COMMIT=<sha>` pin a commit. The core
and classic-db move together: `InstallFullDB.sh` refuses a world database that is behind the core's
`sql/updates`, so update both at once (step 10).

### Our patches

None yet. Like zrwotlk, they will live under `tools/classic` and be applied in
`~/classic/source` before step 4, in the order listed here; `PATCHNOTES.md` records each one.

## 4. Configure and compile

```sh
~/zrclassic/tools/classic/install_classic.sh build
```

which runs:

```sh
cmake -S ~/classic/source -B ~/classic/source/build \
  -DCMAKE_INSTALL_PREFIX=$HOME/classic/server -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_EXTRACTORS=ON -DBUILD_PLAYERBOTS=OFF -DBUILD_AHBOT=OFF -DPCH=ON
cmake --build ~/classic/source/build -j"$(nproc)"
cmake --install ~/classic/source/build
```

Run it inside `tmux` so it survives a dropped SSH session. If the machine runs out of memory, use
fewer jobs (`JOBS=2`, or `JOBS=1`).

| Option | Meaning |
|---|---|
| `-DCMAKE_INSTALL_PREFIX=$HOME/classic/server` | where install puts `bin/` and `etc/` |
| `-DBUILD_EXTRACTORS=ON` | also build the client-data extractors (`ad`, `vmap_extractor`, `vmap_assembler`, `MoveMapGen`) into `bin/tools`. Upstream's default is OFF. |
| `-DBUILD_PLAYERBOTS=ON` (`PLAYERBOTS=1`) | the playerbots module ([cmangos/playerbots](https://github.com/cmangos/playerbots)), which cmake downloads into `src/modules/PlayerBots`. Run the build before step 5 so the database stage finds its SQL. Settings in `etc/aiplayerbot.conf`. |
| `-DBUILD_AHBOT=ON` (`AHBOT=1`) | the auction house bot; settings in `etc/ahbot.conf` |
| `-DPCH=ON` | precompiled headers (upstream's default), a faster build |
| `-DCMAKE_BUILD_TYPE=RelWithDebInfo` (`BUILD_TYPE=RelWithDebInfo`) | keep debug information for crash backtraces |

Afterwards `~/classic/server/bin` holds `mangosd` and `realmd`, `bin/tools` the extractors, and
`~/classic/server/etc` the `.conf.dist` files (`mangosd`, `realmd`, `anticheat`; with playerbots also
`aiplayerbot` and `ahbot`).

## 5. Databases

CMaNGOS Classic uses four databases: `classicmangos` (world), `classiccharacters`, `classicrealmd`
(accounts and realm list) and `classiclogs`, and logs in as `mangos`. classic-db's `InstallFullDB.sh`
creates and fills all four:

```sh
export MYSQL_ROOT_PASS='mysql-root-password' DB_PASS='choose-a-password'
~/zrclassic/tools/classic/install_classic.sh databases
```

The stage stops if any of the four databases already has tables (`FORCE_DB=1` drops and recreates them,
losing characters and accounts). Otherwise it writes `~/classic/classic-db/InstallFullDB.config`
(readable only by you; it holds `DB_PASS`) and runs:

```sh
cd ~/classic/classic-db
./InstallFullDB.sh -InstallAll root "$MYSQL_ROOT_PASS" DeleteAll
```

That creates the `mangos@localhost` user and the four databases, imports the core's `sql/base`, the
full world dump (`Full_DB/ClassicDB_*.sql.gz`) and classic-db's updates, ACID (creature AI scripts),
ScriptDev2 data, locales, the DBC fix-ups, and the core's `sql/updates`. The stage ends with table counts
and the number of creatures, game objects and realms.

`DB_PASS` may not contain spaces or `; " ' $ \` \ # &`: it goes into a bash file, SQL strings and the
`.conf` connection strings. Don't keep the default `mangos`.

Without the script: run `./InstallFullDB.sh` once (it writes `InstallFullDB.config`), set
`MYSQL_PASSWORD` and `CORE_PATH="$HOME/classic/source"` in it, then run it again and choose
"Install all databases" from its menu.

Unlike TrinityCore, `mangosd` does not apply SQL updates itself: after a `git pull` you run
`./InstallFullDB.sh -World` and `-UpdateCore` (step 10).

## 6. Client data

The server needs `dbc`, `maps`, `vmaps` and (optionally) `mmaps` extracted from a **1.12.1 (5875)**
client. Copy the client to the VM (only its `Data/` folder is read), then:

```sh
~/zrclassic/tools/classic/install_classic.sh extract ~/wow-1121-client
```

which runs, in `~/classic/server/bin/tools`:

```sh
D=~/classic/server/data C=~/wow-1121-client
./ad -i "$C" -o "$D"                          # dbc/ maps/ Cameras/
./vmap_extractor -d "$C/Data" -o "$D"         # Buildings/
mkdir -p "$D/vmaps" && ./vmap_assembler "$D/Buildings" "$D/vmaps"
rm -rf "$D/Buildings"
cp ~/classic/source/contrib/extractor_scripts/config.json .
mkdir -p "$D/mmaps" && ./MoveMapGen --silent --configInputPath config.json \
  --offMeshInput offmesh.txt --threads "$(nproc)" --workdir "$D/" --buildGameObjects   # an hour or more
```

`MMAPS=0` skips the movement maps; creatures then walk through walls and fall through floors, so build
them before playing. `MoveMapGen` reads `config.json` and `offmesh.txt` from the current folder; `make
install` only copies `offmesh.txt`, so the script copies `config.json` from the source. Upstream's
`ExtractResources.sh` (also in `bin/tools`) does the same from a menu.

## 7. Configuration

```sh
DB_PASS='choose-a-password' REALM_ADDRESS=192.168.x.x ~/zrclassic/tools/classic/install_classic.sh configure
```

copies every `.conf.dist` in `~/classic/server/etc` to `.conf` (keeping ones you already have unless
`FORCE=1`; `chmod 600`, they hold the database password) and sets:

| File | Setting | Value |
|---|---|---|
| `mangosd.conf` | `DataDir` | `"/home/<you>/classic/server/data"` (default `"."`) |
| `mangosd.conf`, `realmd.conf` | `LogsDir` | `"/home/<you>/classic/server/logs"` (created) |
| `mangosd.conf` | `LoginDatabaseInfo`, `WorldDatabaseInfo`, `CharacterDatabaseInfo`, `LogsDatabaseInfo` | `"127.0.0.1;3306;mangos;<DB_PASS>;classicrealmd"` (and `classicmangos`, `classiccharacters`, `classiclogs`) |
| `realmd.conf` | `LoginDatabaseInfo` | the same `classicrealmd` line |

With `REALM_ADDRESS` (and optionally `REALM_NAME`) it also sets the realm list, which ships as
`MaNGOS` on `127.0.0.1`:

```sh
mysql -u mangos -p -h 127.0.0.1 classicrealmd -e "UPDATE realmlist SET address = '192.168.x.x' WHERE id = 1"
```

Both servers read their `.conf` from `../etc/`, relative to the folder they are started from, so always
start them from `~/classic/server/bin`. Rates and the other game settings are in `mangosd.conf`
(`Rate.XP.Kill`, `Rate.XP.Quest`, `PlayerLimit`, ...).

## 8. First start, ports and the first account

Each in its own `tmux` window:

```sh
cd ~/classic/server/bin && ./realmd
cd ~/classic/server/bin && ./mangosd
```

`mangosd` loads the world and ends at its console prompt (`mangos>`). If it exits early, read
`~/classic/server/logs/Server.log`: "Correct *.map files not found in path ..." means `DataDir` is
wrong or client data is missing (step 6); "... database indicates that this database is out
of date!" means the core is newer than the databases (run step 10's database commands).

At the `mangosd` console, create an account and make it a GM:

```
account create myname mypassword
account set gmlevel myname 3
```

Open these TCP ports if the VM has a firewall:

| Port | Server | Use |
|---|---|---|
| 3724 | realmd | login and realm list |
| 8085 | mangosd | character select and entering the world |

To keep `mangosd` running after a crash or a `.server restart`, start it from a loop inside `tmux`:

```sh
cd ~/classic/server/bin
while true; do ./mangosd; echo "mangosd exited ($?), restarting in 10s (Ctrl-C to stop)"; sleep 10; done
```

## 9. Client

A 1.12.1 (5875) client needs no launcher. Point it at the server in `realmlist.wtf` in the client's
main folder (next to `WoW.exe`; in 1.12 it is not under `Data/`):

```
set realmlist 192.168.x.x
```

## 10. Updating

```sh
DB_PASS='choose-a-password' ~/zrclassic/tools/classic/install_classic.sh source build
cd ~/classic/classic-db
./InstallFullDB.sh -World        # reload world content from the new classic-db, plus core world updates
./InstallFullDB.sh -UpdateCore   # core sql/updates for characters, realmd and logs
```

`-World` reimports the whole world dump (the world database holds no characters or accounts, so
nothing of yours is lost) and then the core's world updates, ScriptDev2, ACID and locales.
Install doesn't overwrite your `.conf` files, only the `.conf.dist` templates; compare the two after an
update for new settings. Stop `mangosd` before the database commands and start it again after.
`./InstallFullDB.sh -Backup full` makes a backup of all four databases first.

## 11. Status

| Step | State |
|---|---|
| 1-2: `install_packages.sh` | not run yet: Debian's mirrors and Oracle's repository can't be reached from our test machine. The package names are Debian 13's; the steps are the ones verified on the WotLK VM 2026-11-29. |
| 3-4: source, compile, install | 2026-12-01: built and installed with GCC 14.2, Boost 1.83 and OpenSSL 3 (Debian 13's compiler and Boost) on Ubuntu 24.04, about 8 minutes on 4 cores. Also with `PLAYERBOTS=1` (adds `aiplayerbot.conf` and `ahbot.conf`). |
| 5: databases | 2026-12-01, MySQL 8.0: 194 / 57 / 13 / 3 tables, 66,537 creatures, 47,430 game objects, 1.5 minutes. With playerbots 206 / 71 tables. A second run stops at the "already has tables" check; `FORCE_DB=1` reinstalls; `-UpdateCore` afterwards finds nothing to apply. |
| 7: configuration | 2026-12-01: `.conf` files written `600`, kept on a second run, realm name and address set. |
| 8: first start | 2026-12-01: `realmd` logs in and adds the realm; `mangosd` connects to all four databases (`Classic DB version 1.12.1 "Melting Pot v2"`) and stops at the missing map files, as expected without client data. |
| 6, 8-9: client data, account, logging in | not tested yet (needs a 1.12.1 client) |
