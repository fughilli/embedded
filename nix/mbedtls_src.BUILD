# Build mbedtls 3.6.5 (+ ESP-IDF v5.5.4 port) FROM SOURCE for the esp32c6, with
# CONFIG_MBEDTLS_DYNAMIC_BUFFER enabled. Replaces the prebuilt
# libmbedtls*/libmbedcrypto/libmbedx509 .a's (dropped from arduino_esp32.BUILD's
# :sdk_libs glob). Struct layout matches the precompiled libesp-tls.a /
# libesp_https_server.a because we compile against the SAME esp_config.h and only
# add DYNAMIC_BUFFER (a port knob, not a struct macro). Dynamic buffers are
# engaged via -Wl,--wrap of the 11 ssl functions (see :dynamic_wrap_linkopts),
# consumed by arduino_esp32.BUILD's :core.
#
# File selection transcribed from esp-idf v5.5.4 components/mbedtls/CMakeLists.txt
# for the C6 (SHA/AES via GDMA; HW MPI/SHA/AES/ECC; HMAC + DIG_SIGN on; LWIP on).
package(default_visibility = ["//visibility:public"])

_MBEDTLS_COPTS = [
    "-march=rv32imac_zicsr_zifencei",
    "-ffunction-sections",
    "-fdata-sections",
    "-fstrict-volatile-bitfields",
    "-fno-jump-tables",
    "-fno-tree-switch-conversion",
    # IDF builds mbedtls -Os (CONFIG_COMPILER_OPTIMIZATION_SIZE, the SDK default); this
    # toolchain adds no -O, so without it the library compiled -O0 (~2x the flash).
    "-Os",
    "-std=gnu17",
    "-w",
    # Enable dynamic buffers. The SDK's sdkconfig.h (on the include path via
    # @arduino_esp32//:sdk_hdrs) does not define CONFIG_MBEDTLS_DYNAMIC_BUFFER, so
    # -D here is the only change. (A port knob read only by port/dynamic/*.c: no
    # public header looks at it, so it stays private.) The config file itself is
    # _MBEDTLS_DEFINES, which consumers must see too.
    "-DCONFIG_MBEDTLS_DYNAMIC_BUFFER=1",
]

# The mbedtls config, as `defines` so it PROPAGATES to every consumer, not just
# copts for this library's own sources. mbedtls struct layouts (ssl_context,
# ssl_config, sha256_context, ...) depend on the config, and a TU that includes
# <mbedtls/*.h> without MBEDTLS_CONFIG_FILE falls back to upstream's default
# mbedtls/mbedtls_config.h — a different config. The prebuilt SDK's define list
# (sdk/<chip>/flags/defines: -DMBEDTLS_CONFIG_FILE="mbedtls/esp_config.h") is not
# carried by @arduino_esp32//:sdk_hdrs, so before this every consumer that did not
# repeat the -D by hand compiled against the default config: the player's netstack
# transport saw a 344 B mbedtls_ssl_context while this library's is 552 B, and
# mbedtls_ssl_init overran its g_ssl by 208 B (splanc #444/#468). The mbedtls/
# headers themselves are byte-identical between the SDK and this source tree; only
# the config differed. Config: a thin wrapper (:ledmapper_mbedtls_config) that
# includes the ESP port's esp_config.h and then shrinks the TLS record length (see
# genrule).
_MBEDTLS_DEFINES = [
    "MBEDTLS_CONFIG_FILE=\\\"mbedtls/esp_config_ledmapper.h\\\"",
]

# ESP32-C3 (rv32imc — NO atomics, unlike the C6's rv32imac) variant of the copts.
# Two differences from the C6 build:
#   1. -march drops the 'a' extension so no lr/sc or amo* is emitted (the C3 would
#      trap on them). The rest of the c3 firmware is already rv32imc via its
#      cc_toolchain; only these from-source mbedtls TUs force -march in copts.
#   2. -DLM_MBEDTLS_NO_HW_ECC makes esp_config_ledmapper.h clear the ESP HW-ECC
#      alt macros: the C3 has no ECC peripheral (no ecc_hal_*/esp_crypto_ecc_*),
#      so mbedtls falls back to its software ECP instead of the (unlinkable) HW
#      port. Paired with :mbedtls_src_esp32c3 dropping port/ecc/*.c from srcs.
_MBEDTLS_COPTS_ESP32C3 = [
    c
    for c in _MBEDTLS_COPTS
    if c != "-march=rv32imac_zicsr_zifencei"
] + [
    "-march=rv32imc_zicsr_zifencei",
]

# The c3 variant's config: the same wrapper, plus LM_MBEDTLS_NO_HW_ECC (point 2
# above). Propagated like _MBEDTLS_DEFINES, so c3 consumers read the config exactly
# as the c3 library was built.
_MBEDTLS_DEFINES_ESP32C3 = _MBEDTLS_DEFINES + ["LM_MBEDTLS_NO_HW_ECC=1"]

# mbedtls core (library/*.c) + 3rdparty ECC (everest, p256-m).
# Everest: compile ONLY the 3 files mbedtls' 3rdparty/everest/CMakeLists.txt
# lists. Hacl_Curve25519_joined.c #includes Hacl_Curve25519.c (and the
# kremlib/legacy .c files), so globbing library/*.c would double-define them.
_MBEDTLS_CORE = glob(
    [
        "mbedtls/library/*.c",
        "mbedtls/3rdparty/p256-m/**/p256-m.c",
    ],
    allow_empty = False,
) + [
    "mbedtls/3rdparty/everest/library/everest.c",
    "mbedtls/3rdparty/everest/library/x25519.c",
    "mbedtls/3rdparty/everest/library/Hacl_Curve25519_joined.c",
]

# ESP-IDF port sources selected for the C6.
_PORT_SRCS = [
    # base
    "port/mbedtls_debug.c",
    "port/esp_platform_time.c",
    "port/net_sockets.c",
    "port/esp_hardware.c",
    "port/esp_mem.c",
    "port/esp_timing.c",
    "port/esp_hmac_pbkdf2.c",
    # MD5 ROM implementation — MBEDTLS_MD5_ALT is set via CONFIG_MBEDTLS_ROM_MD5
    # in the SDK sdkconfig, so md.c/md5.c call esp_md5_* from here.
    "port/md/esp_md.c",
    # SHA (core / GDMA)
    "port/sha/esp_sha.c",
    "port/sha/core/sha.c",
    "port/sha/core/esp_sha_gdma_impl.c",
    "port/sha/core/esp_sha1.c",
    "port/sha/core/esp_sha256.c",
    "port/sha/core/esp_sha512.c",
    # AES (DMA / GDMA)
    "port/aes/esp_aes_common.c",
    "port/aes/esp_aes_xts.c",
    "port/aes/esp_aes_gcm.c",
    "port/aes/dma/esp_aes.c",
    "port/aes/dma/esp_aes_gdma_impl.c",
    "port/aes/dma/esp_aes_dma_core.c",
    # shared GDMA
    "port/crypto_shared_gdma/esp_crypto_shared_gdma.c",
    # MPI
    "port/bignum/esp_bignum.c",
    "port/bignum/bignum_alt.c",
    # ECC
    "port/ecc/esp_ecc.c",
    "port/ecc/ecc_alt.c",
    # Digital Signature peripheral (esp_ds)
    "port/esp_ds/esp_rsa_sign_alt.c",
    "port/esp_ds/esp_rsa_dec_alt.c",
    "port/esp_ds/esp_ds_common.c",
    # dynamic buffers — the feature
    "port/dynamic/esp_mbedtls_dynamic_impl.c",
    "port/dynamic/esp_ssl_cli.c",
    "port/dynamic/esp_ssl_srv.c",
    "port/dynamic/esp_ssl_tls.c",
]

# ESP32-C3 port sources: identical to the C6 set minus the HW-ECC port. The C3 has
# no ECC accelerator, so port/ecc/esp_ecc.c (ecc_hal_*/esp_crypto_ecc_* — absent on
# the C3) and port/ecc/ecc_alt.c (the MBEDTLS_ECP_MUL_ALT provider, disabled for the
# C3 by esp_config_ledmapper.h under -DLM_MBEDTLS_NO_HW_ECC) are dropped, matching
# IDF's own `if(CONFIG_SOC_ECC_SUPPORTED)` gate. mbedtls then uses its software ECP.
_PORT_SRCS_ESP32C3 = [s for s in _PORT_SRCS if not s.startswith("port/ecc/")]

# Wrapper mbedtls config: include the ESP port config, then shrink the TLS
# record length 16 KB -> 8 KB. On the C6 the per-handshake dynamic buffer alloc
# (~17 KB contiguous) was failing (-0x7F00 / "alloc(17058) failed") in a
# fragmented heap even with ~27 KB free; an 8 KB record needs only ~8.7 KB
# contiguous. A -D can't do this (esp_config.h aliases the macro to the
# CONFIG_ value from sdkconfig.h, which wins), so override AFTER including it.
# DYNAMIC_BUFFER keeps the record buffer off the ssl-context struct, so the
# smaller length is ABI-safe vs the prebuilt esp-tls / esp_https_server. Our
# largest message (a ~4 KB 256-LED submit_map) stays well under 8 KB.
genrule(
    name = "ledmapper_mbedtls_config",
    outs = ["cfg/mbedtls/esp_config_ledmapper.h"],
    cmd = """cat > $@ <<'HDR'
#include "mbedtls/esp_config.h"
#undef MBEDTLS_SSL_MAX_CONTENT_LEN
#define MBEDTLS_SSL_MAX_CONTENT_LEN 6144
#undef MBEDTLS_SSL_IN_CONTENT_LEN
#define MBEDTLS_SSL_IN_CONTENT_LEN 6144
#undef MBEDTLS_SSL_OUT_CONTENT_LEN
#define MBEDTLS_SSL_OUT_CONTENT_LEN 6144
/* On-device self-signed cert (re)issuance needs the X.509/PK/PEM writers, which
   the ESP config prunes. Purely additive (new writer functions + a separate
   mbedtls_x509write_cert struct we own); no ssl-context struct changes, so
   ABI-safe against the prebuilt esp-tls / esp_https_server. */
#ifndef MBEDTLS_X509_CREATE_C
#define MBEDTLS_X509_CREATE_C
#endif
#ifndef MBEDTLS_X509_CRT_WRITE_C
#define MBEDTLS_X509_CRT_WRITE_C
#endif
#ifndef MBEDTLS_PK_WRITE_C
#define MBEDTLS_PK_WRITE_C
#endif
#ifndef MBEDTLS_PEM_WRITE_C
#define MBEDTLS_PEM_WRITE_C
#endif
/* ESP32-C3 (LM_MBEDTLS_NO_HW_ECC, set only by :mbedtls_src_esp32c3's copts): the C3
   has no HW ECC peripheral, so clear the ESP HW-ECC alt macros the port's esp_config.h
   turns on from CONFIG_MBEDTLS_HARDWARE_ECC. This makes ecp.c compile its software
   point-multiply/verify (instead of expecting the HW alt) and makes ecc_alt.c empty.
   No-op on the C6 (macro undefined there). Self-contained: paired with the c3 srcs
   dropping port/ecc/*.c so esp_ecc.c's ecc_hal_* refs never reach the link. */
#if defined(LM_MBEDTLS_NO_HW_ECC)
#undef MBEDTLS_ECP_MUL_ALT
#undef MBEDTLS_ECP_MUL_ALT_SOFT_FALLBACK
#undef MBEDTLS_ECP_VERIFY_ALT
#undef MBEDTLS_ECP_VERIFY_ALT_SOFT_FALLBACK
#endif
HDR
""",
)

cc_library(
    name = "mbedtls_src",
    srcs = _MBEDTLS_CORE + _PORT_SRCS,
    hdrs = glob([
        "mbedtls/include/**/*.h",
        "mbedtls/library/*.h",
        "mbedtls/3rdparty/**/*.h",
        "port/**/*.h",
    ]) + [":ledmapper_mbedtls_config"],
    # Port include dirs MUST precede mbedtls/include: the port ships wrapper
    # headers (e.g. mbedtls/bignum.h, mbedtls/gcm.h, mbedtls/ecp.h) that
    # `#include_next` the upstream ones to add ESP-only prototypes such as
    # mbedtls_mpi_exp_mod_soft. For #include_next to see the upstream header,
    # the port's mbedtls/ dir must come first on the -I search path.
    includes = [
        # Generated wrapper config dir (holds mbedtls/esp_config_ledmapper.h).
        "cfg",
        "port/include",
        "port/aes/include",
        "port/aes/dma/include",
        "port/sha/core/include",
        "mbedtls/include",
        "mbedtls/library",
        "mbedtls/3rdparty/everest/include",
        # everest sources #include "Hacl_Curve25519.h" / kremlib headers by
        # bare name; its CMakeLists adds these two as private include dirs.
        "mbedtls/3rdparty/everest/include/everest",
        "mbedtls/3rdparty/everest/include/everest/kremlib",
        "mbedtls/3rdparty/p256-m",
    ],
    copts = _MBEDTLS_COPTS,
    defines = _MBEDTLS_DEFINES,
    # Our symbols must satisfy the precompiled esp-tls/https_server callers.
    alwayslink = True,
    # esp_* / soc / hal / lwip / freertos headers the port pulls in — PRIVATE so
    # the (esp32c6) SDK's ~315 -I dirs are used to compile mbedtls's own sources
    # but are NOT re-propagated to consumers. Consumers (the player app / netstack)
    # already carry their own chip's SDK include set via //libs/board:arduino_core;
    # propagating the c6 set on top overflowed the g++ -> cc1plus argv on the c3
    # build (c6 + c3 include lists). implementation_deps keeps mbedtls chip-neutral.
    implementation_deps = ["@arduino_esp32//:sdk_hdrs"],
)

# ESP32-C3 variant of :mbedtls_src. Same core + port sources MINUS the HW-ECC port
# (the C3 has no ECC accelerator; see _PORT_SRCS_ESP32C3), built rv32imc (no atomics)
# with -DLM_MBEDTLS_NO_HW_ECC so the software ECP is used. It still compiles against
# the (c6) SDK headers via implementation_deps — matching :mbedtls_src, which the
# C3 image already links successfully for the AES/SHA/MPI/DS paths (those resolve
# against the c3 SDK archives); only the ECC path had no c3 symbols to resolve to.
# Consumed by @arduino_esp32//:core_esp32c3 in place of :mbedtls_src.
cc_library(
    name = "mbedtls_src_esp32c3",
    srcs = _MBEDTLS_CORE + _PORT_SRCS_ESP32C3,
    hdrs = glob([
        "mbedtls/include/**/*.h",
        "mbedtls/library/*.h",
        "mbedtls/3rdparty/**/*.h",
        "port/**/*.h",
    ]) + [":ledmapper_mbedtls_config"],
    includes = [
        "cfg",
        "port/include",
        "port/aes/include",
        "port/aes/dma/include",
        "port/sha/core/include",
        "mbedtls/include",
        "mbedtls/library",
        "mbedtls/3rdparty/everest/include",
        "mbedtls/3rdparty/everest/include/everest",
        "mbedtls/3rdparty/everest/include/everest/kremlib",
        "mbedtls/3rdparty/p256-m",
    ],
    copts = _MBEDTLS_COPTS_ESP32C3,
    defines = _MBEDTLS_DEFINES_ESP32C3,
    alwayslink = True,
    implementation_deps = ["@arduino_esp32//:sdk_hdrs"],
)

# The 11 --wrap flags that route the ssl entrypoints through the dynamic-buffer
# shims (__wrap_* live in port/dynamic/*.c; __real_* resolve from :mbedtls_src).
# arduino_esp32.BUILD's :core adds these to its linkopts.
DYNAMIC_WRAP_LINKOPTS = [
    "-Wl,--wrap=mbedtls_ssl_write_client_hello",
    "-Wl,--wrap=mbedtls_ssl_handshake_client_step",
    "-Wl,--wrap=mbedtls_ssl_tls13_handshake_client_step",
    "-Wl,--wrap=mbedtls_ssl_handshake_server_step",
    "-Wl,--wrap=mbedtls_ssl_read",
    "-Wl,--wrap=mbedtls_ssl_write",
    "-Wl,--wrap=mbedtls_ssl_session_reset",
    "-Wl,--wrap=mbedtls_ssl_free",
    "-Wl,--wrap=mbedtls_ssl_setup",
    "-Wl,--wrap=mbedtls_ssl_send_alert_message",
    "-Wl,--wrap=mbedtls_ssl_close_notify",
]
