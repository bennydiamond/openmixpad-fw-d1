/*
 * boot_gate.c - The button held during boot: what a hold of a given length means (see boot_gate.h).
 */
#include "boot_gate.h"

gate_phase_t gate_phase(uint64_t held_ms) {
    if (held_ms < GATE_RECOVERY_UNTIL_MS) return GATE_PHASE_RECOVERY;
    if (held_ms < GATE_ARMED_FROM_MS) return GATE_PHASE_COUNTDOWN;
    if (held_ms < GATE_STUCK_AFTER_MS) return GATE_PHASE_ARMED;
    return GATE_PHASE_STUCK;
}

gate_result_t gate_on_release(uint64_t held_ms) {
    switch (gate_phase(held_ms)) {
    case GATE_PHASE_RECOVERY: return GATE_RECOVERY;
    case GATE_PHASE_ARMED: return GATE_RESET;
    default: return GATE_NORMAL; /* the countdown cancels; after "stuck" it is already cancelled */
    }
}

gate_result_t gate_on_hold(uint64_t held_ms) {
    return held_ms >= GATE_STUCK_AFTER_MS + GATE_STUCK_SHOW_MS ? GATE_NORMAL : GATE_WAIT;
}

unsigned gate_countdown_s(uint64_t held_ms) {
    if (held_ms >= GATE_ARMED_FROM_MS) return 0;
    return (unsigned)((GATE_ARMED_FROM_MS - held_ms + 999u) / 1000u);
}

int gate_exit_code(gate_result_t r) {
    if (r == GATE_RECOVERY) return GATE_EXIT_RECOVERY;
    if (r == GATE_RESET) return GATE_EXIT_RESET;
    return GATE_EXIT_NORMAL;
}
