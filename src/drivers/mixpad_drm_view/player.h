#ifndef MIXPAD_PLAYER_H
#define MIXPAD_PLAYER_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*player_commit_fn)(void);
typedef void (*player_complete_fn)(void);

/* Initialize player subsystem with DRM target parameters */
int player_init(uint8_t *drm_map, uint32_t width, uint32_t height, uint32_t pitch, player_commit_fn commit_fn);

/* Start playback of video (local file, RTSP, or HTTP URL) in background thread.
 * If loop != 0, restarts automatically on EOF until player_stop() is called.
 * on_complete is invoked on non-looping playback completion.
 * Returns 0 on success, negative error code on failure. */
int player_start(const char *filepath, int loop, player_complete_fn on_complete);

/* Stop playback synchronously and release media resources. */
void player_stop(void);

/* Check if player is currently active */
int player_is_playing(void);

/* Get currently playing media path (or NULL if idle) */
const char *player_get_current_path(void);

/* Free any global player resources */
void player_cleanup(void);

#ifdef __cplusplus
}
#endif

#endif /* MIXPAD_PLAYER_H */
