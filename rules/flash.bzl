"""Convenience `bazel run` targets that flash firmware to a connected board.

`esptool_flash` writes a full bootable ESP32 image (bootloader + partition table
+ boot_app0 + app) via esptool; `picotool_flash` loads a UF2 via picotool. Both
build the firmware as a normal dependency, then exec the Nix-provided tool over
the artifacts. Extra CLI args pass through, e.g.:

    bazel run //apps/blink_esp32c6:flash -- --port /dev/ttyACM0

`pyocd_debug` opens an interactive GDB session on a connected target over a
CMSIS-DAP / ST-Link probe (pyocd gdbserver + arm-none-eabi-gdb).
"""

load("//rules:firmware.bzl", "debug_elf")
load("//tools/pyocd:defs.bzl", "py_entry_binary")

# Canonical Bazel Bash runfiles library initializer (v3).
_RUNFILES_INIT = r'''#!/usr/bin/env bash
set -euo pipefail
# --- begin runfiles.bash initialization v3 ---
set -uo pipefail; set +e; f=bazel_tools/tools/bash/runfiles/runfiles.bash
source "${RUNFILES_DIR:-/dev/null}/$f" 2>/dev/null || \
  source "$(grep -sm1 "^$f " "${RUNFILES_MANIFEST_FILE:-/dev/null}" | cut -f2- -d' ')" 2>/dev/null || \
  source "$0.runfiles/$f" 2>/dev/null || \
  { echo>&2 "ERROR: cannot find runfiles.bash"; exit 1; }; f=; set -e
# --- end runfiles.bash initialization v3 ---
'''

def _rloc(ctx, f):
    # Runfiles lookup key for a File: strip the leading `../` for external repos,
    # otherwise prefix with the (main) workspace name.
    sp = f.short_path
    if sp.startswith("../"):
        return sp[len("../"):]
    return ctx.workspace_name + "/" + sp

def _launcher(ctx, tool_file, parts, runfiles_extra, pass_args_last = False, pre = []):
    """parts: ordered list of ('lit', str) or ('file', File) forming the argv
    after the tool. runfiles_extra: extra depset/list of files to stage.

    pass_args_last: where the launcher's own `"$@"` (pass-through CLI args) goes.
    Default False places it right after the tool (before `parts`) — correct for
    tools whose global options precede the subcommand, e.g. esptool
    (`esptool --port X write-flash ...`). True places it after `parts` — correct
    for tools whose extra flags trail the subcommand/filename, e.g. picotool
    device selection (`picotool load -x <uf2> -f`).

    pre: literal args placed right after the tool, BEFORE the caller's "$@", so the
    caller can override them (e.g. a later `-b 115200` wins over a default --baud)."""
    argv = ['"$(rlocation %s)"' % _rloc(ctx, tool_file)] + ["'%s'" % p for p in pre]
    if not pass_args_last:
        argv.append('"$@"')
    files = [tool_file]
    for kind, val in parts:
        if kind == "lit":
            argv.append("'%s'" % val)
        else:
            argv.append('"$(rlocation %s)"' % _rloc(ctx, val))
            files.append(val)
    if pass_args_last:
        argv.append('"$@"')
    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(out, _RUNFILES_INIT + "exec " + " ".join(argv) + "\n", is_executable = True)
    runfiles = ctx.runfiles(files = files + runfiles_extra)
    runfiles = runfiles.merge(ctx.attr._bash_runfiles[DefaultInfo].default_runfiles)
    return [DefaultInfo(executable = out, runfiles = runfiles)]

# ---------------------------------------------------------------------------
# ESP32 (esptool)
# ---------------------------------------------------------------------------
def _esptool_flash_impl(ctx):
    parts = [
        ("lit", "--chip"), ("lit", ctx.attr.chip),
        ("lit", "write-flash"),
        ("lit", "--flash-mode"), ("lit", ctx.attr.flash_mode),
        ("lit", "--flash-freq"), ("lit", ctx.attr.flash_freq),
        ("lit", "--flash-size"), ("lit", ctx.attr.flash_size),
        ("lit", ctx.attr.bootloader_offset), ("file", ctx.file.bootloader),
        ("lit", "0x8000"), ("file", ctx.file.partitions),
        ("lit", "0xe000"), ("file", ctx.file.boot_app0),
        ("lit", "0x10000"), ("file", ctx.file.app),
    ]
    pre = ["--baud", ctx.attr.baud] if ctx.attr.baud else []
    return _launcher(ctx, ctx.file.tool, parts, ctx.files.tool_data, pre = pre)

esptool_flash = rule(
    implementation = _esptool_flash_impl,
    executable = True,
    doc = "Flash a full bootable ESP32 image (bootloader+partitions+app).",
    attrs = {
        "chip": attr.string(default = "esp32c6"),
        "app": attr.label(mandatory = True, allow_single_file = True),
        # These default to this module's (esp32c6) artifacts — the label defaults
        # resolve in THIS .bzl's repo, so consumers only pass `app`. Override for
        # another chip / partition layout.
        "bootloader": attr.label(
            default = "//libs/board:esp32c6_bootloader_bin",
            allow_single_file = True,
        ),
        "partitions": attr.label(
            default = "@arduino_esp32//:partitions_default",
            allow_single_file = True,
        ),
        "boot_app0": attr.label(
            default = "@arduino_esp32//:boot_app0",
            allow_single_file = True,
        ),
        # 0x0 on ESP32-C2/C3/C6/H2/S3; the original ESP32 and S2 use 0x1000.
        "bootloader_offset": attr.string(default = "0x0"),
        # "keep" = don't re-stamp the bootloader image header at write time;
        # the header already carries the right mode/freq/size from elf2image.
        "flash_mode": attr.string(default = "keep"),
        "flash_freq": attr.string(default = "keep"),
        "flash_size": attr.string(default = "keep"),
        # Default --baud for the flash ("" = esptool's own default, 115200). Passed
        # before the caller's args, so `bazel run ... -- -b 460800` still overrides it.
        # Only a UART bridge (CP210x/CH34x) gains from it: a native USB-Serial-JTAG
        # moves at USB speed whatever the nominal baud.
        "baud": attr.string(default = ""),
        "tool": attr.label(default = "@esptool//:bin", allow_single_file = True, cfg = "exec"),
        "tool_data": attr.label(default = "@esptool//:all", allow_files = True, cfg = "exec"),
        "_bash_runfiles": attr.label(default = "@bazel_tools//tools/bash/runfiles"),
    },
)

# ---------------------------------------------------------------------------
# RP2350 (picotool)
# ---------------------------------------------------------------------------
def _picotool_flash_impl(ctx):
    # `load -x` writes the UF2 and reboots into the app. The board must be in
    # BOOTSEL (USB mass-storage / picoboot); pass `-- -f` to force a running
    # board into BOOTSEL first. Pass-through args trail the filename, where
    # picotool's device-selection flags belong (pass_args_last).
    parts = [("lit", "load"), ("lit", "-x"), ("file", ctx.file.uf2)]
    return _launcher(ctx, ctx.file.tool, parts, ctx.files.tool_data, pass_args_last = True)

picotool_flash = rule(
    implementation = _picotool_flash_impl,
    executable = True,
    doc = "Load a UF2 to an RP2350 in BOOTSEL mode via picotool.",
    attrs = {
        "uf2": attr.label(mandatory = True, allow_single_file = True),
        "tool": attr.label(default = "@picotool//:bin", allow_single_file = True, cfg = "exec"),
        "tool_data": attr.label(default = "@picotool//:all", allow_files = True, cfg = "exec"),
        "_bash_runfiles": attr.label(default = "@bazel_tools//tools/bash/runfiles"),
    },
)

# ---------------------------------------------------------------------------
# pyOCD (SWD/JTAG over CMSIS-DAP / ST-Link) — for chips without built-in DFU
# ---------------------------------------------------------------------------
# Drives //tools/pyocd:pyocd (pip-vendored pyOCD + Nix libusb) to flash a
# firmware_binary's ELF over a debug probe. Unlike the picotool/esptool rules,
# the "tool" here is a py_binary, so we exec it via rlocation and stage ITS
# runfiles (hermetic interpreter, wheels, staged Nix libusb) alongside the ELF.
def _pyocd_flash_impl(ctx):
    # The ELF (addresses embedded) is the cleanest input for pyOCD's loader; take
    # it from the firmware_binary `elf` output group rather than the raw .bin.
    elf = ctx.attr.firmware[OutputGroupInfo].elf.to_list()[0]
    tool = ctx.executable.pyocd

    # --format elf: the `elf` output group is a symlink to the extension-less
    # cc_binary, and pyOCD infers format from the resolved path's extension —
    # which has none, so state it explicitly instead of relying on the name.
    argv = ['"$(rlocation %s)"' % _rloc(ctx, tool), "flash", "--target", "'%s'" % ctx.attr.target, "--format", "elf"]
    if ctx.attr.frequency:
        argv += ["--frequency", "'%s'" % ctx.attr.frequency]
    argv.append('"$(rlocation %s)"' % _rloc(ctx, elf))
    argv.append('"$@"')  # extra CLI args pass through (e.g. --probe <uid>)

    out = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(out, _RUNFILES_INIT + "exec " + " ".join(argv) + "\n", is_executable = True)

    runfiles = ctx.runfiles(files = [elf])
    runfiles = runfiles.merge(ctx.attr.pyocd[DefaultInfo].default_runfiles)
    runfiles = runfiles.merge(ctx.attr._bash_runfiles[DefaultInfo].default_runfiles)
    return [DefaultInfo(executable = out, runfiles = runfiles)]

pyocd_flash = rule(
    implementation = _pyocd_flash_impl,
    executable = True,
    doc = "Flash a firmware_binary's ELF to a connected target via pyOCD " +
          "(SWD/JTAG over a CMSIS-DAP or ST-Link probe). For MCUs without " +
          "built-in DFU, e.g. the STM32G0B1.",
    attrs = {
        "firmware": attr.label(
            mandatory = True,
            doc = "A firmware_binary target; its `elf` output group is flashed.",
        ),
        "target": attr.string(
            mandatory = True,
            doc = "pyOCD target type (e.g. `stm32g0b1xx`). A chip outside " +
                  "pyOCD's built-ins needs its CMSIS pack: " +
                  "`bazel run //tools/pyocd -- pack install <target>`.",
        ),
        "frequency": attr.string(
            default = "",
            doc = "Optional SWD/JTAG clock in Hz (e.g. `4000000`).",
        ),
        "pyocd": attr.label(
            default = "//tools/pyocd:pyocd",
            executable = True,
            cfg = "exec",
            doc = "pyOCD binary; override with a pyocd_binary carrying your own packs.",
        ),
        "_bash_runfiles": attr.label(default = "@bazel_tools//tools/bash/runfiles"),
    },
)

# ---------------------------------------------------------------------------
# pyocd_debug — interactive GDB on a real target via pyOCD + arm-none-eabi-gdb
# ---------------------------------------------------------------------------
def pyocd_debug(name, firmware, target, flash = True, frequency = "", pyocd = None, **kwargs):
    """An interactive GDB session on a connected target over a debug probe.

    `firmware` is a firmware_binary (its `elf` output group is loaded for symbols
    and, unless `flash = False`, flashed). `flash = False` attaches to and debugs
    an already-running target. `target` is the pyOCD target type (e.g. stm32g0b1xx).
    `pyocd` overrides the pyOCD binary (a pyocd_binary carrying your own packs).

        bazel run //apps/blink_stm32g0b1:debug            # load + debug
        bazel run //apps/blink_stm32g0b1:debug -- --probe <uid>
    """
    # Rebuild the ELF with debug info (--strip=never + -ggdb3) for the session.
    debug_elf(
        name = name + "_elf",
        firmware = firmware,
        output_group = "elf",
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    # Label() so the macro's own labels resolve in this repo when called from another.
    pyocd = pyocd or Label("//tools/pyocd:pyocd")
    gdb = Label("@arm_gcc//:gdb")
    args = [
        "--elf=$(rlocationpath :%s_elf)" % name,
        "--target=%s" % target,
        "--gdb=$(rlocationpath %s)" % gdb,
        "--pyocd=$(rlocationpath %s)" % pyocd,
    ]
    if flash:
        args.append("--load")
    if frequency:
        args.append("--frequency=%s" % frequency)
    py_entry_binary(
        name = name,
        module = "pyocd_debug_main",
        args = args,
        data = [
            ":" + name + "_elf",
            gdb,
            Label("@arm_gcc//:all"),
            pyocd,
        ],
        deps = [Label("//tools/pyocd:pyocd_debug_lib")],
        tags = ["manual"],  # a bazel-run hardware tool, not built by //...
        **kwargs
    )
