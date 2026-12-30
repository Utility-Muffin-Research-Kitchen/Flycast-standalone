# Flycast Standalone for Leaf / Miniloong Pocket 1

Reproducible standalone Flycast builds for Dreamcast, Atomiswave, Naomi,
Naomi GD-ROM, and Naomi 2 on Leaf for the Miniloong Pocket 1. The first target is performance
and compatibility parity with the validated MinUI reference while using the
latest stable upstream Flycast release.

Primary commands:

```sh
make build-mlp1
make verify-mlp1
make package-mlp1
```

The distributable lane builds inside the digest-pinned published
`xylem-toolchain` image and the locked flag files recorded in
`locks/build-inputs.lock.json`, so a clean clone needs neither a local
`xylem-toolchain` checkout nor a locally tagged image. `scripts/fetch-build-inputs.sh`
fetches and hash-verifies the flags; upstream source and all generated artifacts
stay in the ignored `workdir/` and `output/` directories.

The lock also declares the toolchain platform and cross triple, every
upstream submodule commit, and the ordered patch series with each patch's
SHA-256. `scripts/check-build-lock.py` enforces them: `fetch-upstream.sh`
refuses a patch series that differs from the lock before it touches the source
and refuses submodules at other commits after checkout, and `build-mlp1.sh`
refuses a toolchain image of another platform or triple. A patch change
therefore always lands with its lock entry.

The package version, `2.7.0`, is declared once as `FLYCAST_PACKAGE_VERSION` in
`upstream.env`. It is exactly three numeric components, follows the upstream
tag's major and minor version, and is emitted as `package_version` in
`build-manifest.json`; `verify-mlp1-package.sh` rejects any other form.

`make package-mlp1` writes `output/mlp1/flycast/`. Leaf stages that directory
(`make xylem-stage XYLEM_STAGE_FLAGS="--emulators flycast"`) and ships it in its
release zips, under:

```text
.system/leaf/platforms/mlp1/emulators/flycast/
```

The current default configuration is the captured standalone parity profile:
native 480p GLES, upright rendering (`rend.Rotate90 = no`), threaded rendering,
per-strip sorting, AICA DSP disabled, and adaptive GPU frame skipping. It
deliberately keeps fixed frame skipping disabled.

Flycast runs as a Wayland client under xylem's compositor, which owns the
display and panel orientation.

## Speed patches

Patches 0008 to 0013 make Flycast faster on small ARM64 devices. They are by
[jokubasver](https://github.com/lcdyk0517/3326_cores_builds) for the RK3326, and
their diffs are unchanged here. The top of each file names its source commit.
They come under the MIT License in `licenses/LICENSE.3326_cores_builds`, which
goes in the package as `licenses/3326_cores_builds-MIT.txt`.

| Patch | What it does |
|---|---|
| 0008 | Skips idle loops, keeps vector maths in NEON registers, runs the sound chip in batches |
| 0009 | Skips idle loops in Windows CE games |
| 0010 | Reaches memory directly in Windows CE games |
| 0011 | Keeps the most used SH4 registers in host registers between blocks |
| 0012 | Reaches the SH4's on-chip RAM directly |
| 0013 | Gives the Mali driver the vertex range of each draw |

They change no settings and no save state format. Three parts of the original
series are left out: the Vulkan patches, because this build has no Vulkan; the
default settings, because Leaf has its own; and the second GL context that swaps
frames, because SDL's Wayland backend can't bind a context without a window.

## RetroAchievements account

The RetroAchievements account is Leaf's, not this emulator's. Jawaka resolves
the account saved in its own Settings > Games > Accounts and exports one
`standalone-ra-account-v1` snapshot to an authorized Flycast launch; this
package carries the `ra-account-v1` capability record that makes Jawaka
willing to send it. There is no second login screen, and nothing here needs
RAOfflineProxy, RetroArch or a shared token store.

Flycast consumes the snapshot in `flycast_init()`, before anything starts the
achievement client, then authenticates through its own rcheevos password
login and stores the resulting token in its own `emu.cfg`. Which revision it
actually committed is recorded beside that file in `.umrk-ra-account`, a small
versioned marker holding the account name, the target revision and a
pending/accepted/signed-out transition -- never a password or a token. Saving,
changing or clearing the account in Leaf takes effect on the next launch.

The wrapper scrubs the snapshot from its own environment on entry and
re-exports it only for the emulator exec, so no helper it runs can read the
password, and the account never reaches argv, the log or `env.sh`. RetroArch's
own credential handoff (`JAWAKA_CHEEVOS_*`) has no place in a standalone
launch: the wrapper drops its values on entry and passes Flycast only the fact
that it was present, which Flycast reports as `stale-retroarch-credentials`.

If `emu.cfg` exists but cannot be read, Flycast's settings are unknown: the
import writes nothing, authenticates nothing and reports it, rather than
replacing the whole file with the three account keys. A marker that exists but
cannot be read counts as managed state that cannot be trusted, never as no
marker.

A Leaf launch also carries `UMRK_FLYCAST_RA_ROUTE`, the launcher's intent for
its offline achievements service. Flycast decides the session's route once the
content and its per-game settings are loaded: no authentication when the
settings could not be read (an unreadable `emu.cfg`), when achievements are
off or when there is no usable account; RetroAchievements directly for
Hardcore; the player's own custom host; otherwise Leaf's service after a
bounded check of `127.0.0.1:8080/leaf/health`, with Retry, Cancel and Play
Anyway when it is not ready. Whether unlocks are being queued is shown under
Settings > General and in the achievements list, which the pause menu opens
for a routed session even when achievements are unavailable.

Host checks:

```sh
make ra-account-contract-test
make ra-account-fault-test
make ra-route-test
make smoke-launch-wrapper
```

The first replays the shared fixtures from public `leaf-contracts`, at the
revision pinned in `locks/contracts.lock.json`, through the emulator's own
classifier, and exercises the marker and every account transition including
the write failures. The second compiles the real account bridge and
configuration store against small host stand-ins (`tests/host-stubs`) with an
`fopen`/`fwrite`/`fflush`/`fsync`/`fclose`/`rename` fault shim, then fails and
interrupts every account write at each boundary (pending marker, configuration
save, accepted marker), with read-only, storage-exhausted and I/O errors, plus
corrupt and unreadable markers, an unreadable `emu.cfg`, a failing log writer
and the login callbacks' failure paths. It asserts that no revision is accepted
without its token, the previous `emu.cfg` survives, and the previously
imported account never comes back. The third proves the wrapper's handoff and
scrubbing.

Flycast's compile-time debug logger is disabled. Its high-frequency CPU and
GD-ROM trace stream can otherwise write more than a megabyte per second to the
SD card and cause audio underruns that do not occur in a release build.

The temporary device probe accepts comma-separated Flycast virtual config
values from `probe-overrides.txt` in the probe root. This keeps tuning arms
isolated from both the packaged defaults and durable user configuration.

The production wrapper keeps configuration under `USERDATA_PATH`, but derives
Flycast data/VMUs and save states from Jawaka's source-specific `SAVES_PATH`
and `STATES_PATH`. It searches the shared RetroArch-compatible `BIOS/dc`
directory, then passes storage, mapping, renderer, and orientation invariants
through Flycast v2.7's native virtual-config options.
The package manifest inventories and hashes every payload file.

Each controller slot keeps one shared VMU (`vmu_save_A1.bin` and so on), as it
did with v2.6. Flycast v2.7 defaults to a separate VMU per game, which would
hide existing saves behind blank per-game cards, so the shipped config sets
`PerGameVmu = no`.

The canonical user-supplied files are `BIOS/dc/dc_boot.bin` (optional but
recommended for Dreamcast), `BIOS/dc/awbios.zip`, `BIOS/dc/naomi.zip`, and
`BIOS/dc/naomi2.zip`. Some Naomi games also require their named BIOS archive.
Current Flycast creates its own writable Dreamcast NVRAM; `dc_flash.bin` is not
required.

The default `Leaf Gamepad` mapping uses **L2/R2** for Dreamcast's analog
triggers. Arcade buttons 1-6 are **A**, **B**, **L1**, **X**, **Y**, and
**R1**; **Select** inserts a coin. Metal Slug 6 therefore uses **L1** for
Grenade. **Menu** opens Flycast's native menu.

Dreamcast defaults to VGA output; Flycast falls back to composite for software
that does not support VGA.

`make verify-mlp1` checks the binary on the host only. To also check its
shared-library resolution on a device, opt in with `VERIFY_ON_DEVICE=1`. The
check pushes the binary to `/tmp` on `ADB_SERIAL`, or on the first online adb
device when `ADB_SERIAL` is unset, runs it with `LD_TRACE_LOADED_OBJECTS=1`,
and removes it:

```sh
make verify-mlp1 VERIFY_ON_DEVICE=1 ADB_SERIAL=<serial>
```

Useful narrow checks:

```sh
make smoke-launch-wrapper
make verify-package-mlp1
make build-lock-test
make package-version-test
make device-check-optin-test
```

No BIOS or game content is included.

You can create complete corresponding source from a clean, committed clone:

```sh
make package-mlp1
make test-dist-source
```

The second command writes `output/dist/flycast-2.7.0-source.tar.gz` and checks
that another export has identical bytes. It includes the packaging scripts,
patched Flycast source, all locked recursive submodules and their licences,
and both locked build flag files. You need Python 3.12 or newer to create or
verify the archive. CI uploads it alongside the payload.

To rebuild it, extract the archive and run `make package-mlp1` in
`flycast-source/`. Cache the digest-pinned Docker image first; the build then
needs no Git metadata, sibling checkout or network access. The source receipt
checks the bundled inputs before compilation. A small CMake patch preserves
the locked upstream version and revision when Git metadata is absent.

`make test-dist-source` also rejects modified source, dependency, patch and
flag files, then rebuilds the extracted archive with host Git/download commands
blocked and the container network disabled. It compares the binary and every
packaged file's bytes and permissions against the ordinary build.
