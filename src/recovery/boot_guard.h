/*
 * boot_guard.h - Boot-loop guard and crash reports of the recovery suite (mixpad_updater boot|crash).
 *
 * Design and rules: docs/architecture/boot_loop_recovery_and_factory_reset.md (sections 3 and 4).
 */
#ifndef MIXPAD_RECOVERY_BOOT_GUARD_H
#define MIXPAD_RECOVERY_BOOT_GUARD_H

/* Exit codes of `boot begin`: what system_init.sh starts. */
#define BOOT_MODE_NORMAL   0
#define BOOT_MODE_RECOVERY 3
#define BOOT_MODE_SAFE     4

/* Failed boots in a row that send the device to Recovery Mode, then to Safe Mode. */
#define BOOT_GUARD_RECOVERY_AT 5
#define BOOT_GUARD_SAFE_AT     8
/* The count that "Try a normal start" sets: one more failure returns to Recovery Mode. */
#define BOOT_GUARD_RETRY_COUNT 4
/* Crash reports kept in /orb_data/crash. */
#define BOOT_GUARD_KEEP_REPORTS 10

/* Runs `mixpad_updater boot ...` (argv[1] == "boot") or `mixpad_updater crash ...` (argv[1] == "crash").
 * Returns the process exit status. */
int boot_guard_cli(int argc, char **argv);

/* Ends a streak of failed boots after a successful update (the update's health gate passed).
 * Writes nothing when there is no streak. */
void boot_guard_end_streak(const char *root_dir, const char *why);

#endif
