// Bare-metal blink for the ATtiny1616 (tinyAVR 1-series) on avr-libc: PA4 toggles at
// ~1 Hz off the default 20 MHz / 6 main clock. No Arduino core; avr-libc's crt and
// vector table. Proves the attiny1616 toolchain compiles, links and packages.
#include <avr/io.h>

#define F_CPU 3333333UL
#include <util/delay.h>

int main(void) {
  PORTA.DIRSET = PIN4_bm;
  for (;;) {
    PORTA.OUTTGL = PIN4_bm;
    _delay_ms(500);
  }
}
