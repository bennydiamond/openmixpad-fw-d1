/*
 * boot_gate_test.c - The timing of the button held during boot (boot_gate.c).
 * Built and run natively by `scripts/test.sh c`.
 */
#include "../boot_gate.h"

#include <stdio.h>

static int failures, checks;

#define CHECK(cond, ...)                                                   \
    do {                                                                   \
        checks++;                                                          \
        if (!(cond)) {                                                     \
            failures++;                                                    \
            fprintf(stderr, "FAIL %s:%d: ", __func__, __LINE__);           \
            fprintf(stderr, __VA_ARGS__);                                  \
            fputc('\n', stderr);                                           \
        }                                                                  \
    } while (0)

static void test_release_meanings(void) {
    CHECK(gate_on_release(0) == GATE_RECOVERY, "an immediate release: Recovery Mode");
    CHECK(gate_on_release(4999) == GATE_RECOVERY, "just before 5 s: Recovery Mode");
    CHECK(gate_on_release(5000) == GATE_NORMAL, "at 5 s: cancel");
    CHECK(gate_on_release(14999) == GATE_NORMAL, "just before 15 s: cancel");
    CHECK(gate_on_release(15000) == GATE_RESET, "at 15 s: factory reset");
    CHECK(gate_on_release(44999) == GATE_RESET, "just before the stuck limit: factory reset");
    CHECK(gate_on_release(45000) == GATE_NORMAL, "after the stuck limit: cancelled");
}

static void test_a_stuck_button_never_erases(void) {
    for (unsigned t = 0; t < 47999; t += 250) {
        CHECK(gate_on_hold(t) == GATE_WAIT, "still waiting at %u ms", t);
    }
    CHECK(gate_on_hold(48000) == GATE_NORMAL, "a button held 48 s ends in a normal start");
    CHECK(gate_exit_code(gate_on_hold(48000)) == GATE_EXIT_NORMAL, "exit code normal");
}

static void test_phases_and_countdown(void) {
    CHECK(gate_phase(0) == GATE_PHASE_RECOVERY && gate_phase(4999) == GATE_PHASE_RECOVERY, "recovery phase");
    CHECK(gate_phase(5000) == GATE_PHASE_COUNTDOWN && gate_phase(14999) == GATE_PHASE_COUNTDOWN, "countdown");
    CHECK(gate_phase(15000) == GATE_PHASE_ARMED && gate_phase(44999) == GATE_PHASE_ARMED, "armed");
    CHECK(gate_phase(45000) == GATE_PHASE_STUCK, "stuck");
    CHECK(gate_countdown_s(5000) == 10, "countdown starts at 10: %u", gate_countdown_s(5000));
    CHECK(gate_countdown_s(5001) == 10, "10 until a full second passed");
    CHECK(gate_countdown_s(14001) == 1, "1 in the last second");
    CHECK(gate_countdown_s(15000) == 0, "0 once armed");
}

static void test_exit_codes(void) {
    CHECK(gate_exit_code(GATE_RECOVERY) == GATE_EXIT_RECOVERY, "recovery 10");
    CHECK(gate_exit_code(GATE_RESET) == GATE_EXIT_RESET, "reset 11");
    CHECK(gate_exit_code(GATE_NORMAL) == GATE_EXIT_NORMAL, "normal 0");
    CHECK(gate_exit_code(GATE_WAIT) == GATE_EXIT_NORMAL, "an unfinished gate is a normal start");
}

int main(void) {
    test_release_meanings();
    test_a_stuck_button_never_erases();
    test_phases_and_countdown();
    test_exit_codes();
    printf("boot gate: %d checks, %d failed\n", checks, failures);
    return failures ? 1 : 0;
}
