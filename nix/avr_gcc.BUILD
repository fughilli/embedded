# BUILD for the @avr_gcc external repo (nix/avr_gcc.nix: avr-gcc 14 + binutils + avr-libc,
# with the multilib-aware gcc wrapper). Tool binaries as labels for cc_toolchain_config,
# plus `all` for the sandbox.
package(default_visibility = ["//visibility:public"])

filegroup(
    name = "all",
    srcs = glob(["**"], allow_empty = False),
)

[
    filegroup(
        name = tool,
        srcs = ["bin/avr-%s" % tool],
    )
    for tool in [
        "gcc",
        "g++",
        "ar",
        "objcopy",
        "objdump",
        "strip",
        "nm",
        "size",
    ]
]
