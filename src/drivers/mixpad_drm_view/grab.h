#ifndef MIXPAD_DRM_GRAB_H
#define MIXPAD_DRM_GRAB_H

/* Captures the active DRM/KMS scanout framebuffer via RGA hardware blit and
 * writes a PNG image to stdout. Returns 0 on success, non-zero on failure. */
int drm_grab_png_stdout(void);

/* Scales an RGBA8888 image read from stdin (src_w x src_h) to dst_w x dst_h
 * via RGA hardware blit and writes raw RGBA8888 pixels to stdout. */
int drm_scale_rgba_stdio(int src_w, int src_h, int dst_w, int dst_h);

#endif
