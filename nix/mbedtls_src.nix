# mbedtls 3.6.5 (espressif fork) source + the ESP-IDF v5.5.4 mbedtls port,
# assembled into one tree so @embedded can build mbedtls FROM SOURCE with
# CONFIG_MBEDTLS_DYNAMIC_BUFFER on (lifts the ~2-concurrent-TLS-session cap on
# the C6). Pins match the prebuilt esp32-arduino-libs SDK exactly
# (versions.txt: esp-idf v5.5.4 735507283d; mbedtls submodule ffb280bb).
#
# The mbedtls .a's from the prebuilt SDK are dropped in arduino_esp32.BUILD and
# replaced by //:mbedtls_src built from this tree. All *headers* the port needs
# (soc/hal/esp_hw_support/…) already ship in the SDK include tree, so this
# derivation carries only mbedtls sources + the port .c/.h.
#
# Layout in $out:
#   mbedtls/{library,include,3rdparty}   (upstream mbedtls)
#   port/**                              (IDF components/mbedtls/port)
let
  pkgs = import <nixpkgs> { };
  mbedtls = pkgs.fetchFromGitHub {
    owner = "espressif";
    repo = "mbedtls";
    rev = "ffb280bb63c78bfec1e1ab55040671768c85c923";
    hash = "sha256-671VYuTxMOLF90UXnBofct5jBQZuBJUoBVueMP3vVUQ=";
  };
  # Only components/mbedtls/port is used; sparseCheckout keeps the fetch small.
  idf = pkgs.fetchFromGitHub {
    owner = "espressif";
    repo = "esp-idf";
    rev = "v5.5.4";
    hash = "sha256-6p+4DO2/KjOel+vLQbbJH7xFNIYAwymKbxepQx3towI=";
  };
in
{
  mbedtls-src = pkgs.runCommand "mbedtls-src" { } ''
    mkdir -p $out
    cp -r ${mbedtls} $out/mbedtls
    cp -r ${idf}/components/mbedtls/port $out/port
    chmod -R u+w $out

    # Dynamic-buffer fix: size the IDLE TX buffer for one protected 2-byte alert.
    # The port only swaps in a full TX buffer inside its --wrap'ed entry points, but
    # mbedtls also sends alerts from paths those wrappers never see: intra-object
    # calls to mbedtls_ssl_send_alert_message, which --wrap cannot redirect
    # (BAD_RECORD_MAC from mbedtls_ssl_read, a pending fatal alert from
    # mbedtls_ssl_handshake, no_renegotiation). Such an alert is encrypted into the
    # 37-byte idle buffer: with AES-GCM, out_msg sits at +21 and the record is
    # 2 B + a 16 B tag, so it ends at 39 and overwrites 2 bytes of heap. The next
    # wrapped call frees the buffer and the heap check panics (CORRUPT HEAP: Bad
    # tail, seen under __wrap_mbedtls_ssl_close_notify -> esp_mbedtls_add_tx_buffer).
    f=$out/port/dynamic/esp_mbedtls_dynamic_impl.c
    grep -q '^#define TX_IDLE_BUFFER_SIZE (MBEDTLS_SSL_HEADER_LEN + CACHE_BUFFER_SIZE)$' $f || {
      echo "mbedtls_src.nix: TX_IDLE_BUFFER_SIZE not found in $f" >&2
      exit 1
    }
    cat > idle.h <<'EOF'
/* Large enough for the idle cache (counter + IV) AND one protected 2-byte alert
 * record written by an unwrapped mbedtls path: header, explicit IV, the alert,
 * MAC/tag, CBC padding (mbedtls pads to at most one block) and the TLS 1.3
 * inner content type. */
#define TX_IDLE_ALERT_LEN (MBEDTLS_SSL_HEADER_LEN + MBEDTLS_MAX_IV_LENGTH + 2 + 1 \
                           + MBEDTLS_SSL_MAC_ADD + MBEDTLS_MAX_BLOCK_LENGTH \
                           + MBEDTLS_SSL_MAX_CID_EXPANSION)
#define TX_IDLE_BUFFER_SIZE (TX_IDLE_ALERT_LEN > MBEDTLS_SSL_HEADER_LEN + CACHE_BUFFER_SIZE \
                             ? TX_IDLE_ALERT_LEN : MBEDTLS_SSL_HEADER_LEN + CACHE_BUFFER_SIZE)
EOF
    sed -i -e '/^#define TX_IDLE_BUFFER_SIZE (MBEDTLS_SSL_HEADER_LEN + CACHE_BUFFER_SIZE)$/{r idle.h' -e 'd}' $f
    grep -q '^#define TX_IDLE_ALERT_LEN' $f
  '';
}
