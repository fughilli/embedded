# Firmware monorepo — ESP32-C6 + ESP32 (WROOM) + RP2350 + STM32G0 on Bazel

Bare-metal firmware built with **Bazel (bzlmod)** using native `cc_library` /
`cc_binary` rules. Cross toolchains, `picotool`/`esptool`, and Arduino core
sources are supplied by **Nix** (via `rules_nixpkgs`); Bazel drives the actual
compile/link. **Rust** modules link into the firmware via `rules_rust` with
bare-metal target triples.

Status: **All four boards build green.** RP2350 (Arm Cortex-M33) → `.uf2`;
ESP32-C6 (RISC-V rv32imac) and classic ESP32/WROOM (Xtensa LX6, dual core) →
`.bin`; STM32G0 (Arm Cortex-M0+) → raw `.bin`. RP2350 and ESP32-C6 link a
`no_std` Rust module into the firmware; the classic ESP32 substitutes a C++
fallback (upstream rustc has no Xtensa backend — that needs the esp-rs fork).
The STM32G0 is a **fully freestanding** target: no Arduino core, its own startup
+ linker script, reusing the RP2350's `@arm_gcc` arm-none-eabi GCC. One toolchain
+ board support serves the whole G0 family (G031…G0B1/G0C1); a part differs only
in its linker memory map and pyOCD target — the demo builds for the **STM32G0B1**
(NUCLEO-G0B1RE). See `WORKLOG.md` for the build/verify commands and notes.

## Layout

| Path | What |
| --- | --- |
| `.claude-container-overlay/Dockerfile` | Installs Nix + Bazelisk (needs container relaunch) |
| `flake.nix`, `nix/` | Nix-provided toolchains + arduino-pico source; BUILD files exposing them |
| `MODULE.bazel` | bzlmod: rule sets, Nix repos, Rust triples, toolchain registration |
| `platforms/` | `board` constraint + `platform()` targets (rp2350, esp32c6, esp32, stm32g0, attiny1616, …) |
| `toolchains/cc/` | Reusable GCC-cross `cc_toolchain_config` + per-board `cc_toolchain` |
| `libs/board/stm32g0/` | Bare-metal STM32G0 family support: startup (vectors + reset), linker-script template + per-part generator (`stm32g0.bzl`), GPIO LED |
| `apps/blink_stm32g0b1/` | Freestanding STM32G0B1 blink (no Arduino; `main()` entry) |
| `tools/pyocd/` | pyOCD flash driver — pip-vendored (rules_python) with libusb substituted from Nix |
| `tools/swd_bridge/` | Raspberry Pi 5 GPIO bit-bang SWD served as a network CMSIS-DAP probe (elaphureLink) for pyOCD |
| `rules/embedded.bzl` | `embedded_binary` rule: platform transition wrapping a cc_binary |
| `rules/firmware.bzl` | `firmware_binary` rule: transition + package a cc_binary → board `.uf2`/`.bin` |
| `rules/arduino_library.bzl` | Repo rule: fetch a library `.zip`, code-generate its BUILD (FastLED uses it) |
| `libs/board/` | Board-support lib + the `arduino_core` facade, chosen by `select()` |
| `libs/pins/` | Per-board pin config (LED data pin via `select()`, `NUM_LEDS`) |
| `rust/blink_timing/` | no_std `rust_static_library` linked into the blink |
| `apps/blink/` | Blink firmware for both boards (GPIO + linked Rust) |
| `apps/rainbow/` | FastLED 64-LED rainbow chaser for both boards |

## Building (after the Nix overlay is in place)

```sh
# One-time: resolve the arduino-pico source hash (see WORKLOG step 3).
nix build .#arduino-pico

# RP2350 (Arm): ELF then flashable UF2
bazel build //apps/blink:rp2350               # blink.elf
bazel build //:blink_rp2350                    # blink.uf2  (alias)

# ESP32-C6 (RISC-V): ELF then flashable BIN
bazel build //:blink_esp32c6                   # blink.bin  (alias)

# Classic ESP32 / ESP32-WROOM (Xtensa LX6): flashable BIN
bazel build //:blink_esp32                     # blink.bin  (alias)

# STM32G0B1 (Arm Cortex-M0+): raw flashable BIN (bare-metal, no Arduino core)
bazel build //:blink_stm32g0b1                 # stm32g0b1.bin  (alias)
#   flash over SWD via pyOCD (below), or: st-flash write stm32g0b1.bin 0x08000000

# FastLED rainbow chaser (64-LED strip) for any board
bazel build //:rainbow_rp2350 //:rainbow_esp32c6 //:rainbow_esp32
```

## Flashing a connected board

```sh
bazel run //apps/blink:flash_rp2350              # picotool load -x (board in BOOTSEL)
bazel run //apps/blink:flash_esp32c6             # esptool write-flash (bootloader+parts+app)
bazel run //apps/blink:flash_esp32c6 -- --port /dev/ttyACM0   # extra args pass through
bazel run //apps/blink:flash_esp32               # classic ESP32/WROOM (bootloader at 0x1000)
bazel run //apps/rainbow:flash_rp2350            # same targets exist for the rainbow app

# STM32G0B1 (no built-in USB DFU): flash the ELF over SWD via pyOCD + a probe.
# The STM32G0 CMSIS pack is vendored (see below), so no manual `pack install`.
bazel run //apps/blink_stm32g0b1:flash_stm32g0b1    # pyocd flash --target stm32g0b1rctx
```

Each `flash` target builds the firmware, then execs the Nix-provided tool over
the artifacts (rules in `rules/flash.bzl`).

### pyOCD as a hermetic flash driver (`//tools/pyocd`)

For targets without a ROM DFU bootloader (the STM32G0B1, and any other
CMSIS-DAP/ST-Link-attached chip), the flash driver is **pyOCD**, vendored
hermetically: the Python package and its deps come from PyPI via `rules_python`,
pinned in `tools/pyocd/requirements.lock` — a **universal** lock resolved by
`uv` (via `rules_uv`) so one file covers Linux/macOS/Windows with environment
markers (pyOCD pulls `hidapi` only off-Linux, so a single-platform lock would
break the macOS build). pyOCD's one native C library, **libusb**, is materialized
from **Nix** (`@libusb`) rather than the prebuilt blob bundled in the
`libusb-package` wheel. The `//tools/pyocd:nix_libusb` wrapper `py_library`
stages the Nix `.so` and points pyusb's `find_library` at it, so the Nix build
is what pyOCD actually `dlopen`s.

```sh
bazel run //tools/pyocd -- list           # enumerate probes (needs a probe + USB)
bazel run //tools/pyocd -- --version      # 0.45.1
bazel run //tools/pyocd:verify_backend    # assert pyusb bound the Nix libusb (no HW)
```

`pyocd_flash` (in `rules/flash.bzl`) wraps this binary; point it at a
`firmware_binary` and a pyOCD target type. Regenerate the universal lock after
editing `tools/pyocd/requirements.in` with `bazel run
//tools/pyocd:requirements.update` (uv, no system Python/uv needed);
`bazel test //tools/pyocd:requirements_test` checks it is current.
`list`/`flash` enumerate USB, so they only complete where a probe (and usbfs
access) is present — reaching that libusb enumeration is itself proof the Nix
libusb is wired in.

#### Network probes (elaphureLink)

`//tools/pyocd` also registers an `elaphurelink` probe type: CMSIS-DAP over TCP
(port 3240), as served by the wireless ESP32 DAP
([wireless-esp32-tools](https://github.com/kerms/wireless-esp32-tools)). Its
other transport, USB/IP, has no client on macOS. Address it explicitly, or list
it by adding hosts:

```sh
bazel run //tools/pyocd -- commander -u elaphurelink:<host> -t <target>
bazel run //tools/pyocd -- list -O elaphurelink.hosts=<host>[,<host>...]
bazel test //tools/pyocd:elaphurelink_probe_test   # fake probe server, no HW
```

The same `--uid elaphurelink:<host>[:port]` works as passthrough for
`pyocd_flash` and `pyocd_debug` targets.

A Raspberry Pi 5 can serve the same protocol by bit-banging SWD on its header GPIOs
(`tools/swd_bridge`, see its README).

#### CMSIS Device Family Packs (`--target` support)

A pyOCD `--target` outside pyOCD's built-ins (e.g. `stm32g0b1rctx`) lives in a
CMSIS Device Family Pack. Packs are **vendored hermetically**, mirroring the pip
lockfile flow (`rules/cmsis_pack.bzl`):

- `tools/pyocd/packs.in` — pyOCD targets to support, one per line.
- `tools/pyocd/packs.lock` — generated JSON: each pack's URL + sha256, resolved
  from `packs.in` via the CMSIS index. Regenerate with
  `bazel run //tools/pyocd:update_packs`. keil.com rate-limits (HTTP 403) after
  a few full index downloads; add `-- --index-cache <dir>` to reuse an existing
  cmsis-pack-manager cache (e.g. the one `pyocd pack find` fills, on macOS
  `~/Library/Application Support/cmsis-pack-manager`). Packs are fetched from
  Arm's `keilpack.azureedge.net` CDN, with keil.com as a fallback URL.
- The `cmsis_packs` module extension turns the lock into **one downloaded repo
  per pack** plus a `@cmsis_packs` hub; `//tools/pyocd` stages them as runfiles
  and auto-passes `--pack` to pack-aware subcommands. So `stm32g0b1rctx` is
  recognized out of the box — no `pyocd pack install`, no `~/.cache` state.
  Currently vendored: `stm32g0b1rctx`.

Add a target: append it to `packs.in`, run `update_packs`, commit the updated
`packs.lock`.

Other modules vendor their own targets the same way. They keep their own
`packs.in`/`packs.lock` and lock them with
`bazel run @firmware//tools/pyocd:update_packs -- --packs-in <dir>/packs.in --lock <dir>/packs.lock`.
They instantiate a hub with a distinct `hub_name` through `@firmware//rules:cmsis_pack.bzl`,
and build their own pyOCD with `pyocd_binary(name, packs = ["@<hub>//:all_packs"])`
from `@firmware//tools/pyocd:defs.bzl`. `pyocd_flash`/`pyocd_debug` take that binary
as `pyocd`. Verify (needs no hardware):
`bazel run //tools/pyocd -- list --targets --source pack | grep <target>`.

## Rust ↔ C/C++ interop

Three mechanisms, demoed under `interop/`:

- **bindgen** (C headers → Rust FFI) — `rust_bindgen_library` from
  `rules_rust_bindgen`, with a Nix libclang toolchain (`//toolchains/bindgen`,
  so we don't compile LLVM from source). See `interop/bindgen`.
- **cbindgen** (Rust → C/C++ header) — `rust_cbindgen` (`rules/cbindgen.bzl`,
  Nix `cbindgen`). Used for real: the blink apps `#include` the generated
  `rust/blink_timing/blink_timing.h` instead of a hand-written `extern "C"`.
- **cxx** (safe C++ ↔ Rust) — the `cxx.rs` BCR module's `rust_cxx_bridge`. See
  `interop/cxx` (host-only: `cxx` uses `std`, so not for `no_std` firmware).

`bazel test //interop/...` exercises them.

Verify (no hardware): `picotool info blink.uf2` / `esptool image-info blink.bin`;
`*-size`/`nm` on the ELF (the Rust `blink_interval_ms` symbol should resolve).

The host needs only Bazelisk + Nix; everything else is hermetic. No board is
required — "done" is a valid `.elf`/`.uf2`, inspected with `arm-none-eabi-size`,
`objdump`, and `picotool info`.

## Design notes

- **`embedded_binary` + transition.** `apps/blink:rp2350` sets
  `//command_line_option:platforms` to `//platforms:rp2350` via an outgoing
  transition, so one `bazel build` retargets the whole subgraph — the cc/Rust
  toolchains resolve to the board and `select()`s pick the board's support code.
- **Nix supplies inputs, Bazel builds.** We do NOT run ESP-IDF/Pico-SDK CMake.
  RP2350 links a prebuilt `libpico.a` (shipped by arduino-pico) + its linker
  script; only the sketch + core are compiled. (ESP32-C6 will link prebuilt
  ESP-IDF `.a` blobs.)
- **Add a third-party Arduino library** with the `arduino` module extension
  (`rules/extensions.bzl`) — point it at a `.zip` and it code-generates a
  `cc_library`. **FastLED** is wired this way in `MODULE.bazel`; its generated
  library depends on `//libs/board:arduino_core` (the `select()` facade) so it
  compiles for whichever board the transition selects. The Arduino *cores*
  themselves come via Nix, not this rule.
- **`firmware_binary` rule** (`rules/firmware.bzl`) builds a board-agnostic
  `cc_binary` for a `board` (via an outgoing platform transition) and packages
  its flashable artifact (`.uf2` via picotool / `.bin` via esptool); the ELF is
  in the `elf` output group. It's a rule (not a macro) whose every label
  resolves in this module's repo, so it works from other modules unchanged — see
  `apps/blink` and `apps/rainbow`.

## Using this repo as a Bazel module

This repo is a bzlmod module named **`firmware`** (`module(name = "firmware")`).
It is not published to the Bazel Central Registry, so add it with an override:

```starlark
# consumer MODULE.bazel
bazel_dep(name = "firmware", version = "0.0.0")
git_override(
    module_name = "firmware",
    remote = "https://github.com/<you>/firmware.git",
    commit = "<sha>",
)
# or: archive_override(module_name="firmware", urls=[...], strip_prefix="...")
# or: local_path_override(module_name="firmware", path="../firmware")
```

**Prerequisite — Nix on the builder.** The cross toolchains, Arduino cores, and
`picotool`/`esptool` all come from Nix via `rules_nixpkgs`. Reuse this repo's
container overlay (`.claude-container-overlay/Dockerfile`) or install the
Determinate nix-installer; then `bazel build` pulls everything hermetically. The
host still needs only Bazelisk + Nix.

Depending on `firmware` gives you graph-wide, with no extra wiring:

- the registered **cc toolchains** (arm-none-eabi / riscv32-esp-elf /
  xtensa-esp-elf), the **Rust** bare-metal toolchains, and the **bindgen**
  toolchain;
- the board **platforms** `@firmware//platforms:rp2350`, `:esp32c6`, and
  `:esp32` (plus the `:is_rp2350` / `:is_esp32c6` / `:is_esp32`
  `config_setting`s).

You can also just build this repo's own targets from your workspace, e.g.
`bazel build @firmware//:rainbow_esp32c6`.

### Build your own firmware app

Write one board-agnostic `cc_binary` depending on the `@firmware//` **wrapper
targets** (they pull in the board-private Nix repos for you), then package + flash
it per board with `firmware_binary` and the flash rules — every label inside
those rules resolves in the `firmware` repo, so this just works:

```starlark
# consumer BUILD.bazel
load("@firmware//rules:firmware.bzl", "firmware_binary")
load("@firmware//rules:flash.bzl", "esptool_flash", "picotool_flash")

cc_binary(
    name = "app",
    srcs = ["app.cpp"],  # #include <Arduino.h>
    target_compatible_with = select({
        "@firmware//platforms:is_rp2350": [],
        "@firmware//platforms:is_esp32c6": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    deps = [
        "@firmware//libs/board:arduino_core",  # the board's Arduino core (provides main())
        # "@firmware//libs/pins",              # LED_DATA_PIN + NUM_LEDS, if useful
    ],
)

firmware_binary(name = "rp2350", binary = ":app", board = "rp2350")    # -> rp2350.uf2
firmware_binary(name = "esp32c6", binary = ":app", board = "esp32c6")  # -> esp32c6.bin

picotool_flash(name = "flash_rp2350", uf2 = ":rp2350")
esptool_flash(name = "flash_esp32c6", app = ":esp32c6")                # bootloader/parts default to firmware's
```

`bazel build //:rp2350` gives the flashable `.uf2`; `bazel build //:rp2350
--output_groups=elf` gives the raw `.elf`; `bazel run //:flash_esp32c6` flashes.

> **Why the wrappers?** `@arduino_pico`, `@arduino_esp32`, `@picotool`, `@fastled`,
> etc. are created by `firmware`'s module extensions and are **private to the
> `firmware` module** — bzlmod does not expose a module's extension repos to its
> consumers. Depend on the `@firmware//…` targets that wrap them
> (`//libs/board:arduino_core`, `//libs/pins`, `//apps/...`), whose internal deps
> resolve in `firmware`'s own repo mapping. The rules above default their tools
> (`@picotool`, `@esptool`, the esp32c6 bootloader/partitions) the same way.

### Reuse the individual rules

All loadable from `@firmware//`, and all use `firmware`-repo label defaults so
they work from a consumer without naming firmware's private repos:

| Load | Provides |
| --- | --- |
| `@firmware//rules:firmware.bzl` | `firmware_binary` (transition + package → `.uf2`/`.bin`) |
| `@firmware//rules:embedded.bzl` | `embedded_binary` (just the platform-transition → `.elf`) |
| `@firmware//rules:flash.bzl` | `esptool_flash` / `picotool_flash` |
| `@firmware//rules:cbindgen.bzl` | `rust_cbindgen` (Rust → C headers) |
| `@firmware//toolchains/cc:cc_toolchain_config.bzl` | the reusable GCC-cross `cc_toolchain_config` |

And the **`arduino`** module extension adds your own Arduino library from a
`.zip`, in your MODULE.bazel:

```starlark
arduino = use_extension("@firmware//rules:extensions.bzl", "arduino")
arduino.library(
    name = "my_lib",
    urls = ["https://.../my_lib-1.0.zip"],
    sha256 = "...",
    strip_prefix = "my_lib-1.0",
    deps = ["@firmware//libs/board:arduino_core"],
)
use_repo(arduino, "my_lib")
```
