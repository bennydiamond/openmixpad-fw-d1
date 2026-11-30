/*
 * boot_guard.h - Boot-loop guard, crash reports and factory reset of the recovery suite
 * (mixpad_updater boot|crash|factory-reset).
 *
 * Design and rules: docs/architecture/boot_loop_recovery_and_factory_reset.md (sections 3, 4 and 7).
 */
#ifndef MIXPAD_RECOVERY_BOOT_GUARD_H
#define MIXPAD_RECOVERY_BOOT_GUARD_H

/* Exit codes of `boot begin`: what system_init.sh starts. */
#define BOOT_MODE_NORMAL   0
#define BOOT_MODE_RECOVERY 3
#define BOOT_MODE_SAFE     4
/* Maintenance is pending (the `pending=` line says which): a factory reset (`factory-reset --run`), a
 * settings restore (`restore --run`), or both, the reset first; then a reboot. */
#define BOOT_MODE_RESET    5

/* Failed boots in a row that send the device to Recovery Mode, then to Safe Mode. */
#define BOOT_GUARD_RECOVERY_AT 5
#define BOOT_GUARD_SAFE_AT     8
/* The count that "Try a normal start" sets: one more failure returns to Recovery Mode. */
#define BOOT_GUARD_RETRY_COUNT 4
/* Crash reports kept in /orb_data/crash. */
#define BOOT_GUARD_KEEP_REPORTS 10

/* Runs `mixpad_updater boot ...`, `mixpad_updater crash ...` or `mixpad_updater factory-reset ...`
 * (argv[1] names the group). Returns the process exit status. */
int boot_guard_cli(int argc, char **argv);

/* Records a factory reset to run at the next boot (the marker of `factory-reset --request`), under
 * root_dir. source: web, recovery or button. Returns 0 on success. */
int boot_guard_request_reset(const char *root_dir, const char *source, int keep_wifi);

/* Ends a streak of failed boots after a successful update (the update's health gate passed).
 * Writes nothing when there is no streak. */
void boot_guard_end_streak(const char *root_dir, const char *why);

#endif
