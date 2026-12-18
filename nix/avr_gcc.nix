# AVR GCC + binutils + avr-libc (tinyAVR / megaAVR targets, e.g. the ATtiny1616), as one
# tree. nixpkgs' avr-gcc wrapper doesn't add avr-libc's per-core multilib directory
# (avr/lib/<multilib>: crt<mcu>.o, lib<mcu>.a, libc.a, libm.a) to the search path, so a
# link for an -mmcu in a non-default multilib fails with "cannot find crt<mcu>.o". The
# wrapper below asks gcc for that directory (-print-multi-directory) and passes it as -B
# and -L, so every AVR part links without per-chip paths in the Bazel toolchain. It finds
# -mmcu on the command line or in an @response file (Bazel's link params).
let
  pkgs = import <nixpkgs> { };
  avr = pkgs.pkgsCross.avr;
  gcc = avr.buildPackages.gcc;
  binutils = avr.buildPackages.binutils;
  libc = gcc.libc;  # avr-libc (the wrapped compiler's libc)
  wrap = name: pkgs.writeShellScriptBin name ''
    mmcu=""
    for a in "$@"; do
      case "$a" in
        -mmcu=*) mmcu="$a" ;;
        # A response file (Bazel links with `@<params>`): look for -mmcu inside it.
        @*)
          f="''${a#@}"
          if [ -f "$f" ]; then
            m="$(grep -o -- '-mmcu=[A-Za-z0-9_]*' "$f" | tail -n 1 || true)"
            if [ -n "$m" ]; then mmcu="$m"; fi
          fi
          ;;
      esac
    done
    extra=""
    if [ -n "$mmcu" ]; then
      d="$(${gcc}/bin/${name} "$mmcu" -print-multi-directory)"
      if [ -d "${libc}/avr/lib/$d" ]; then
        extra="-B${libc}/avr/lib/$d -L${libc}/avr/lib/$d"
      fi
    fi
    exec ${gcc}/bin/${name} $extra "$@"
  '';
in
{
  avr-gcc = pkgs.symlinkJoin {
    name = "avr-gcc";
    # The wrappers first: symlinkJoin keeps the first bin/avr-gcc it sees.
    paths = [ (wrap "avr-gcc") (wrap "avr-g++") gcc binutils libc ];
  };
}
