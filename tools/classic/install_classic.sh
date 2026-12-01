#!/usr/bin/env bash
# Build, install and configure CMaNGOS Classic (mangos-classic, WoW 1.12.1 build 5875) on Debian 13.
#
# Run as your normal user (not root), after install_packages.sh has installed the build tools and
# MySQL 8.4. Everything goes under one folder, ~/classic by default:
#
#   ~/classic/source           mangos-classic checkout (build/ inside it)
#   ~/classic/classic-db       classic-db checkout (world database content and InstallFullDB.sh)
#   ~/classic/server           CMAKE_INSTALL_PREFIX: bin/ (mangosd, realmd, bin/tools/ extractors),
#                              etc/ (.conf files), data/ (client data), logs/
#
# Usage:
#   export MYSQL_ROOT_PASS='mysql-root-password'   # for the databases stage only
#   export DB_PASS='choose-a-password'             # password for the 'mangos' database user
#   ./install_classic.sh                           # all stages: source build databases configure
#   ./install_classic.sh build configure           # only the named stages, in the order given
#   ./install_classic.sh extract /path/to/1.12.1-client
#
# Stages:
#   source     clone (or update) mangos-classic and classic-db
#   build      cmake + compile + install (with the extractors)
#   databases  create classicmangos/classiccharacters/classicrealmd/classiclogs and the 'mangos'
#              user with classic-db's InstallFullDB.sh, and fill them. Refuses to touch databases that
#              already have tables unless FORCE_DB=1 (which DROPS them).
#   configure  write etc/mangosd.conf and etc/realmd.conf (and the other .conf files) from their
#              .conf.dist; sets data/log folders and database logins. Keeps existing .conf files
#              unless FORCE=1. With REALM_ADDRESS=192.168.x.x also sets the realm list address.
#   extract    extract dbc, maps, vmaps (and mmaps unless MMAPS=0) from a 1.12.1 client folder (the
#              one with WoW.exe and Data/) into server/data. mmaps take an hour or more.
#
# Optional settings (environment):
#   CLASSIC_HOME=~/classic   where everything goes
#   CORE_BRANCH=master       mangos-classic branch;  CORE_COMMIT / DB_COMMIT pin a commit
#   PLAYERBOTS=0             1 builds the playerbots module (cmangos/playerbots, fetched by cmake)
#   AHBOT=0                  1 builds the auction house bot
#   JOBS=$(nproc)            compile jobs; lower it if the compiler is killed for lack of memory
#   BUILD_TYPE=Release       or RelWithDebInfo for crash backtraces
#   DB_USER=mangos           database user the servers log in with
#   REALM_NAME               realm name shown in the realm list (configure stage)
set -euo pipefail

BASE=${CLASSIC_HOME:-$HOME/classic}
SRC=$BASE/source
DBREPO=$BASE/classic-db
PREFIX=$BASE/server
BUILD=$SRC/build
CORE_REPO=${CORE_REPO:-https://github.com/cmangos/mangos-classic.git}
DB_REPO=${DB_REPO:-https://github.com/cmangos/classic-db.git}
CORE_BRANCH=${CORE_BRANCH:-master}
PLAYERBOTS=${PLAYERBOTS:-0}
AHBOT=${AHBOT:-0}
JOBS=${JOBS:-$(nproc)}
BUILD_TYPE=${BUILD_TYPE:-Release}
DB_USER=${DB_USER:-mangos}
MYSQL_ROOT_USER=${MYSQL_ROOT_USER:-root}
DBS=(classicmangos classiccharacters classicrealmd classiclogs)

say() { printf '\n>>> %s\n' "$*"; }
die() { echo "error: $*" >&2; exit 1; }
onoff() { [ "$1" = 1 ] && echo ON || echo OFF; }
yesno() { [ "$1" = 1 ] && echo YES || echo NO; }

if [ "$(id -u)" = 0 ] && [ "${ALLOW_ROOT:-0}" != 1 ]; then
    die "run this as the user that runs the servers, not root (ALLOW_ROOT=1 if root really runs them)"
fi

# The password ends up in a bash file (InstallFullDB.config), in SQL strings and in the
# "host;port;user;password;db" strings of the .conf files: keep it to characters safe in all three.
check_pass() {
    DB_PASS=${DB_PASS:?set DB_PASS to the password for the $DB_USER database user}
    case "$DB_PASS$DB_USER" in
        *[\;\"\'\$\`\\\#\&[:space:]]*) die "DB_USER/DB_PASS must not contain spaces or ; \" ' \$ \` \\ # &" ;;
    esac
    [ "$DB_PASS" != mangos ] || echo "warning: DB_PASS is the well-known default 'mangos'; choose another" >&2
}

# clone_or_update <url> <dir> <branch> <commit>
clone_or_update() {
    if [ -d "$2/.git" ]; then
        git -C "$2" fetch origin "$3"
        if [ -n "$(git -C "$2" status --porcelain --untracked-files=no)" ]; then
            echo "note: $2 has local changes (patches?); leaving it at $(git -C "$2" rev-parse --short HEAD)"
            return
        fi
        git -C "$2" checkout -q "$3"
        git -C "$2" merge -q --ff-only "origin/$3"
    else
        git clone -b "$3" "$1" "$2"
    fi
    [ -z "$4" ] || git -C "$2" checkout -q "$4"
    echo "$(basename "$2"): $(git -C "$2" log -1 --format='%h %cs %s')"
}

stage_source() {
    say "source: mangos-classic and classic-db in $BASE"
    mkdir -p "$BASE"
    clone_or_update "$CORE_REPO" "$SRC" "$CORE_BRANCH" "${CORE_COMMIT:-}"
    clone_or_update "$DB_REPO" "$DBREPO" master "${DB_COMMIT:-}"
}

stage_build() {
    say "build: $BUILD_TYPE, $JOBS jobs, playerbots $(onoff "$PLAYERBOTS"), ahbot $(onoff "$AHBOT")"
    [ -f "$SRC/CMakeLists.txt" ] || die "$SRC has no source; run the source stage first"
    cmake -S "$SRC" -B "$BUILD" \
        -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_BUILD_TYPE="$BUILD_TYPE" \
        -DBUILD_EXTRACTORS=ON \
        -DBUILD_PLAYERBOTS="$(onoff "$PLAYERBOTS")" \
        -DBUILD_AHBOT="$(onoff "$AHBOT")" \
        -DPCH=ON
    cmake --build "$BUILD" -j "$JOBS"
    cmake --install "$BUILD"
    ls -l "$PREFIX/bin/mangosd" "$PREFIX/bin/realmd"
}

stage_databases() {
    check_pass
    MYSQL_ROOT_PASS=${MYSQL_ROOT_PASS:?set MYSQL_ROOT_PASS to the MySQL root password}
    [ -x "$DBREPO/InstallFullDB.sh" ] || die "$DBREPO has no InstallFullDB.sh; run the source stage first"
    [ -d "$SRC/sql/updates/mangos" ] || die "$SRC is not a mangos-classic checkout"
    local mysql_bin; mysql_bin=$(command -v mysql) || die "the mysql client is not installed (install_packages.sh)"
    say "databases: ${DBS[*]}, user '$DB_USER'@'localhost'"

    local rootsql=("$mysql_bin" -u "$MYSQL_ROOT_USER" -N -s)
    MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e 'SELECT 1' >/dev/null || die "cannot log in to MySQL as $MYSQL_ROOT_USER"
    local db n
    for db in "${DBS[@]}"; do
        n=$(MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$db'")
        if [ "$n" != 0 ] && [ "${FORCE_DB:-0}" != 1 ]; then
            die "database '$db' already has $n tables; FORCE_DB=1 drops and recreates all four (characters and accounts are lost)"
        fi
    done

    # InstallFullDB.sh reads its settings from InstallFullDB.config next to it (same keys it
    # writes itself on a first run). FORCE_WAIT=NO skips its 10 s "Press CTRL+C" countdown.
    (umask 077; cat > "$DBREPO/InstallFullDB.config" <<EOF
# Written by zrclassic install_classic.sh
MYSQL_HOST="localhost"
MYSQL_PORT="3306"
MYSQL_USERNAME="$DB_USER"
MYSQL_PASSWORD="$DB_PASS"
MYSQL_USERIP="localhost"
WORLD_DB_NAME="classicmangos"
REALM_DB_NAME="classicrealmd"
CHAR_DB_NAME="classiccharacters"
LOGS_DB_NAME="classiclogs"
MYSQL_PATH="$mysql_bin"
MYSQL_DUMP_PATH="$(command -v mysqldump || true)"
CORE_PATH="$SRC"
LOCALES="YES"
FORCE_WAIT="NO"
DEV_UPDATES="NO"
AHBOT="$(yesno "$AHBOT")"
PLAYERBOTS_DB="$(yesno "$PLAYERBOTS")"
EOF
)
    # -InstallAll <root user> <root password> DeleteAll: drop and recreate the four databases and
    # the user, import the core's base SQL, classic-db's full world dump, its updates, ACID
    # (creature AI scripts), ScriptDev2 data, locales, and the core's sql/updates. It also applies
    # the playerbots module's SQL when the module was fetched by the build (src/modules/PlayerBots).
    (cd "$DBREPO" && ./InstallFullDB.sh -InstallAll "$MYSQL_ROOT_USER" "$MYSQL_ROOT_PASS" DeleteAll)

    echo
    for db in "${DBS[@]}"; do
        echo "$db: $(MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$db'") tables"
    done
    echo "creatures: $(MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e 'SELECT COUNT(*) FROM classicmangos.creature')," \
         "gameobjects: $(MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e 'SELECT COUNT(*) FROM classicmangos.gameobject')," \
         "realms: $(MYSQL_PWD=$MYSQL_ROOT_PASS "${rootsql[@]}" -e 'SELECT COUNT(*) FROM classicrealmd.realmlist')"
}

# set_key <file> <key> <value>: replace the "Key = ..." line, keeping the file's layout
set_key() {
    grep -qE "^$2[[:space:]]*=" "$1" || die "$2 not found in $1"
    sed -i -E "s#^($2[[:space:]]*=).*#\1 \"$3\"#" "$1"
}

stage_configure() {
    check_pass
    local etc=$PREFIX/etc
    [ -f "$etc/mangosd.conf.dist" ] || die "$etc/mangosd.conf.dist not found; run the build stage first"
    say "configure: $etc"
    mkdir -p "$PREFIX/data" "$PREFIX/logs"

    local dist conf
    for dist in "$etc"/*.conf.dist; do
        conf=${dist%.dist}
        if [ -f "$conf" ] && [ "${FORCE:-0}" != 1 ]; then
            echo "keeping existing $conf (FORCE=1 overwrites it)"
            continue
        fi
        cp "$dist" "$conf"
        chmod 600 "$conf"
        case "$(basename "$conf")" in
            mangosd.conf)
                set_key "$conf" DataDir "$PREFIX/data"
                set_key "$conf" LogsDir "$PREFIX/logs"
                set_key "$conf" LoginDatabaseInfo     "127.0.0.1;3306;$DB_USER;$DB_PASS;classicrealmd"
                set_key "$conf" WorldDatabaseInfo     "127.0.0.1;3306;$DB_USER;$DB_PASS;classicmangos"
                set_key "$conf" CharacterDatabaseInfo "127.0.0.1;3306;$DB_USER;$DB_PASS;classiccharacters"
                set_key "$conf" LogsDatabaseInfo      "127.0.0.1;3306;$DB_USER;$DB_PASS;classiclogs"
                ;;
            realmd.conf)
                set_key "$conf" LogsDir "$PREFIX/logs"
                set_key "$conf" LoginDatabaseInfo "127.0.0.1;3306;$DB_USER;$DB_PASS;classicrealmd"
                ;;
        esac
        echo "wrote $conf"
    done

    if [ -n "${REALM_ADDRESS:-}${REALM_NAME:-}" ]; then
        local set=()
        [ -z "${REALM_ADDRESS:-}" ] || set+=("address = '$REALM_ADDRESS'")
        [ -z "${REALM_NAME:-}" ] || set+=("name = '${REALM_NAME//\'/}'")
        local IFS=,
        MYSQL_PWD=$DB_PASS mysql -u "$DB_USER" -h 127.0.0.1 classicrealmd -e "UPDATE realmlist SET ${set[*]} WHERE id = 1"
        unset IFS
        MYSQL_PWD=$DB_PASS mysql -u "$DB_USER" -h 127.0.0.1 classicrealmd -e "SELECT id, name, address, port FROM realmlist"
    fi
}

stage_extract() {
    local client=${1:?usage: install_classic.sh extract /path/to/1.12.1-client}
    client=$(realpath "$client")
    local tools=$PREFIX/bin/tools data=$PREFIX/data
    [ -d "$client/Data" ] || die "$client has no Data/ folder (the folder with WoW.exe and Data/)"
    [ -x "$tools/ad" ] || die "$tools/ad not found; run the build stage first"
    say "extract: $client -> $data (mmaps: $([ "${MMAPS:-1}" = 1 ] && echo yes || echo no))"
    mkdir -p "$data"
    cd "$tools"
    ./ad -i "$client" -o "$data"                         # dbc/ maps/ Cameras/
    ./vmap_extractor -d "$client/Data" -o "$data"        # Buildings/
    mkdir -p "$data/vmaps"
    ./vmap_assembler "$data/Buildings" "$data/vmaps"
    rm -rf "$data/Buildings"
    if [ "${MMAPS:-1}" = 1 ]; then
        # MoveMapGen reads config.json and offmesh.txt from the current folder; make install only
        # copies offmesh.txt
        cp "$SRC/contrib/extractor_scripts/config.json" "$tools/"
        mkdir -p "$data/mmaps"
        ./MoveMapGen --silent --configInputPath config.json --offMeshInput offmesh.txt \
            --threads "$JOBS" --workdir "$data/" --buildGameObjects
    fi
    ls "$data"
}

stages=("$@")
[ ${#stages[@]} -gt 0 ] || stages=(source build databases configure)
while [ ${#stages[@]} -gt 0 ]; do
    case "${stages[0]}" in
        source|build|databases|configure) "stage_${stages[0]}"; stages=("${stages[@]:1}") ;;
        extract) stage_extract "${stages[1]:-}"; stages=("${stages[@]:2}") ;;
        *) die "unknown stage '${stages[0]}' (source build databases configure extract)" ;;
    esac
done

say "done"
if [ $# -eq 0 ]; then
    cat <<EOF
Next:
  1. Client data:  $0 extract /path/to/1.12.1-client     (guide step 6)
  2. Start, each in its own tmux window:
       cd $PREFIX/bin && ./realmd
       cd $PREFIX/bin && ./mangosd
  3. At the mangosd console:  account create <name> <password>  then  account set gmlevel <name> 3
EOF
fi
