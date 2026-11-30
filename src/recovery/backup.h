/*
 * backup.h - Settings backup and restore of the recovery suite (mixpad_updater backup|restore).
 *
 * Design and rules: docs/architecture/settings_backup_and_restore.md.
 */
#ifndef MIXPAD_RECOVERY_BACKUP_H
#define MIXPAD_RECOVERY_BACKUP_H

/* The archive format this suite writes and reads. */
#define BACKUP_FORMAT 1

/* Runs `mixpad_updater backup ...` (argv[1] == "backup") or `mixpad_updater restore ...`
 * (argv[1] == "restore"). Returns the process exit status. */
int backup_cli(int argc, char **argv);

#endif
