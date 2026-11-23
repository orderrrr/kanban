# vendor

Third-party code built from source by `build.zig`. Nothing is fetched at build time. `log` and `snapshot` were copied from `~/wrk/devex/meter/vendor/` on 03/11/2026, at the commits below.

| Directory | Source | Commit | Licence | Local changes |
|---|---|---|---|---|
| `log/` | https://github.com/orderrrr/log | `44ed250` | the user's own | none |
| `snapshot/` | https://github.com/orderrrr/snapshot.zig (test-only) | `0b70a96` | the user's own | none; its example and its own snapshots are left out |
| `log/ztracy/` | https://github.com/zig-gamedev/ztracy, carried inside `log` | `d95d2a1` | MIT | Fixed for Zig 0.17 (in `log` upstream). Here only: the `system_sdk` dependency and the macOS branch that used it are removed from `build.zig` and `build.zig.zon`. It only added a frameworks path for cross-compiling to macOS (44 MB); native macOS and Linux builds don't need it. |
| `sqlite/` | https://sqlite.org/2026/sqlite-amalgamation-3540100.zip (SQLite 3.54.1, the amalgamation), downloaded 23/11/2026; SHA3-256 of the zip `92281c86e2957f9b9305890f9ac04204caa7b677cc868dc326d942689df28e30`, as listed on https://sqlite.org/download.html | release 3.54.1 | public domain | none to `sqlite3.c` and `sqlite3.h`; `build.zig` and `build.zig.zon` are added here, and `shell.c` and `sqlite3ext.h` are left out |
