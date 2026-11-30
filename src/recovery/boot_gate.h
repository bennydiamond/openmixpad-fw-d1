/*
 * boot_gate.h - The button held during boot: what a hold of a given length means.
 *
 * mixpad_recovery_lcd --boot-gate draws the screens and reads the button; this file only decides, so
 * the timing is tested without a screen or a button. The rules are in
 * docs/architecture/boot_loop_recovery_and_factory_reset.md (section 8.3).
 */
#ifndef MIXPAD_RECOVERY_BOOT_GATE_H
#define MIXPAD_RECOVERY_BOOT_GATE_H

#include <stdint.h>

/* Times since the gate's screen appeared. */
#define GATE_RECOVERY_UNTIL_MS 5000u   /* release before: Recovery Mode */
#define GATE_ARMED_FROM_MS     15000u  /* release after: factory reset */
#define GATE_STUCK_AFTER_MS    45000u  /* still held 30 s after that: the button is stuck, cancel */
#define GATE_STUCK_SHOW_MS     3000u   /* how long the "stuck" screen stays */

/* Exit codes of mixpad_recovery_lcd --boot-gate. */
#define GATE_EXIT_NORMAL   0
#define GATE_EXIT_RECOVERY 10
#define GATE_EXIT_RESET    11
/* The button was held, then the reset cancelled (or the button stuck): a normal start, said apart from a
 * button that was not held at all so that the boot can log it. */
#define GATE_EXIT_CANCELLED 12

typedef enum {
    GATE_PHASE_RECOVERY,   /* release now: Recovery Mode */
    GATE_PHASE_COUNTDOWN,  /* release now: cancel */
    GATE_PHASE_ARMED,      /* release now: factory reset */
    GATE_PHASE_STUCK       /* held too long: cancelled */
} gate_phase_t;

typedef enum {
    GATE_WAIT,
    GATE_NORMAL,
    GATE_RECOVERY,
    GATE_RESET
} gate_result_t;

/* The screen to show while the button has been held for held_ms. */
gate_phase_t gate_phase(uint64_t held_ms);

/* What a release after held_ms means. Only a release confirms a reset: a jammed button never erases. */
gate_result_t gate_on_release(uint64_t held_ms);

/* What happens while the button is still held: GATE_WAIT, or GATE_NORMAL once the stuck screen has been
 * shown long enough. */
gate_result_t gate_on_hold(uint64_t held_ms);

/* Whole seconds left before the reset is armed (the countdown on screen), 0 once armed. */
unsigned gate_countdown_s(uint64_t held_ms);

/* The exit code of a result. */
int gate_exit_code(gate_result_t r);

#endif
