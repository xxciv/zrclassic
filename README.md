# zrclassic

Notes and tools for running [CMaNGOS Classic](https://github.com/cmangos/mangos-classic) (mangos-classic),
a World of Warcraft: Classic 1.12.1 (build 5875) server emulator, with the
[classic-db](https://github.com/cmangos/classic-db) world database, on Debian 13.

- [`docs/cmangos-classic-debian13.md`](docs/cmangos-classic-debian13.md): building the core natively on
  Debian 13 with GCC 14 and MySQL 8.4, creating and filling the databases, extracting client data,
  configuring and starting `realmd` and `mangosd`, and connecting a client. Each step shows both the
  script and the commands it runs.
- [`tools/classic/install_packages.sh`](tools/classic/install_packages.sh): run as root (`su -`) on a
  fresh Debian 13: build tools, the Boost libraries the core needs, and MySQL 8.4 LTS from Oracle's
  repository (Debian 13 only packages MariaDB).
- [`tools/classic/install_classic.sh`](tools/classic/install_classic.sh): run as your normal user:
  clones the core and classic-db, compiles and installs to `~/classic/server`, creates and fills the four
  databases, writes `mangosd.conf` and `realmd.conf`, and extracts client data. Runs every stage, or only
  the ones you name (`source`, `build`, `databases`, `configure`, `extract`).
- [`PATCHNOTES.md`](PATCHNOTES.md): every change to our scripts and patches, newest first, with what to
  do to pick it up.

The layout follows our other builds: [zrbfacore](https://github.com/xxciv/zrbfacore) (BFA 8.3.7) and
[zrwotlk](https://github.com/xxciv/zrwotlk) (WotLK 3.3.5).
