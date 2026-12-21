#ifndef MIXPAD_DRM_GRAB_H
#define MIXPAD_DRM_GRAB_H

/* Captures the active DRM/KMS scanout framebuffer via RGA hardware blit and
 * writes a PNG image to stdout. Returns 0 on success, non-zero on failure. */
int drm_grab_png_stdout(void);

#endif
