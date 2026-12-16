// kgrab: grab frames from a Kinect for Xbox 360 via libfreenect (camera subdevice only).
//
// Usage: kgrab <video> <depth> <seconds> <outdir>
//   video: rgb | ir | rgbhi | irhi | none
//   depth: mm | reg | none        (reg = depth registered to the RGB image)
//
// Writes to <outdir>:
//   video.raw  - raw frames (rgb24 for rgb*, gray8 for ir*), one after another
//   depth.raw  - depth visualised as rgb24 (near = bright, far = dark, no data = red)
//   depth_mm.raw - raw uint16 millimetres per pixel (little endian)
//   stats.txt  - resolution, frame counts and fps
// Build: clang -O2 -o kgrab kgrab.c $(pkg-config --cflags --libs libfreenect)

#include <libfreenect.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static FILE *f_video, *f_depth, *f_depth_mm;
static int video_frames, depth_frames;
static int video_w, video_h, depth_w = 640, depth_h = 480;
static uint8_t *depth_rgb;
static volatile sig_atomic_t stop;

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void on_sig(int s) { (void)s; stop = 1; }

static void video_cb(freenect_device *dev, void *data, uint32_t ts) {
    (void)dev; (void)ts;
    freenect_frame_mode m = freenect_get_current_video_mode(dev);
    // IR modes deliver 640x488 / 1280x1024; write exactly what we got.
    fwrite(data, 1, m.bytes, f_video);
    video_frames++;
}

static void depth_cb(freenect_device *dev, void *data, uint32_t ts) {
    (void)dev; (void)ts;
    uint16_t *mm = data;
    int n = depth_w * depth_h;
    for (int i = 0; i < n; i++) {
        uint16_t d = mm[i];
        uint8_t *p = depth_rgb + 3 * i;
        if (d == 0) { p[0] = 200; p[1] = 0; p[2] = 0; continue; }
        // 500 mm -> 255, 4500 mm -> 20
        int v = 255 - (int)((d - 500) * 235 / 4000);
        if (v < 20) v = 20;
        if (v > 255) v = 255;
        p[0] = p[1] = p[2] = (uint8_t)v;
    }
    fwrite(depth_rgb, 1, n * 3, f_depth);
    fwrite(mm, 2, n, f_depth_mm);
    depth_frames++;
}

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: kgrab <rgb|ir|rgbhi|irhi|none> <mm|reg|none> <seconds> <outdir>\n");
        return 2;
    }
    const char *vmode = argv[1], *dmode = argv[2], *dir = argv[4];
    double seconds = atof(argv[3]);
    char path[1024];

    freenect_context *ctx;
    if (freenect_init(&ctx, NULL) < 0) { fprintf(stderr, "freenect_init failed\n"); return 1; }
    freenect_set_log_level(ctx, FREENECT_LOG_WARNING);
    freenect_select_subdevices(ctx, FREENECT_DEVICE_CAMERA);
    int count = freenect_num_devices(ctx);
    if (count < 1) { fprintf(stderr, "No Kinect camera found\n"); freenect_shutdown(ctx); return 1; }

    freenect_device *dev;
    if (freenect_open_device(ctx, &dev, 0) < 0) { fprintf(stderr, "Could not open Kinect camera\n"); freenect_shutdown(ctx); return 1; }

    int want_video = strcmp(vmode, "none") != 0, want_depth = strcmp(dmode, "none") != 0;
    if (want_video) {
        freenect_resolution res = strstr(vmode, "hi") ? FREENECT_RESOLUTION_HIGH : FREENECT_RESOLUTION_MEDIUM;
        freenect_video_format fmt = strncmp(vmode, "ir", 2) == 0 ? FREENECT_VIDEO_IR_8BIT : FREENECT_VIDEO_RGB;
        freenect_frame_mode m = freenect_find_video_mode(res, fmt);
        if (!m.is_valid || freenect_set_video_mode(dev, m) < 0) { fprintf(stderr, "Video mode %s not supported\n", vmode); return 1; }
        video_w = m.width; video_h = m.height;
        snprintf(path, sizeof path, "%s/video.raw", dir);
        f_video = fopen(path, "wb");
        freenect_set_video_callback(dev, video_cb);
    }
    if (want_depth) {
        freenect_depth_format fmt = strcmp(dmode, "reg") == 0 ? FREENECT_DEPTH_REGISTERED : FREENECT_DEPTH_MM;
        freenect_frame_mode m = freenect_find_depth_mode(FREENECT_RESOLUTION_MEDIUM, fmt);
        if (!m.is_valid || freenect_set_depth_mode(dev, m) < 0) { fprintf(stderr, "Depth mode %s not supported\n", dmode); return 1; }
        depth_w = m.width; depth_h = m.height;
        depth_rgb = malloc((size_t)depth_w * depth_h * 3);
        snprintf(path, sizeof path, "%s/depth.raw", dir);
        f_depth = fopen(path, "wb");
        snprintf(path, sizeof path, "%s/depth_mm.raw", dir);
        f_depth_mm = fopen(path, "wb");
        freenect_set_depth_callback(dev, depth_cb);
    }

    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);
    if (want_video && freenect_start_video(dev) < 0) { fprintf(stderr, "start_video failed\n"); return 1; }
    if (want_depth && freenect_start_depth(dev) < 0) { fprintf(stderr, "start_depth failed\n"); return 1; }

    double t0 = now(), first = 0;
    while (!stop && now() - t0 < seconds) {
        if (freenect_process_events(ctx) < 0) { fprintf(stderr, "process_events error\n"); break; }
        if (!first && (video_frames || depth_frames)) first = now();
    }
    double t1 = now();

    if (want_video) freenect_stop_video(dev);
    if (want_depth) freenect_stop_depth(dev);
    freenect_close_device(dev);
    freenect_shutdown(ctx);

    double span = first ? t1 - first : 0;
    snprintf(path, sizeof path, "%s/stats.txt", dir);
    FILE *st = fopen(path, "w");
    for (FILE *o = stdout; o; o = (o == stdout ? st : NULL)) {
        fprintf(o, "video=%s %dx%d frames=%d fps=%.1f\n", vmode, video_w, video_h, video_frames, span > 0 ? video_frames / span : 0);
        fprintf(o, "depth=%s %dx%d frames=%d fps=%.1f\n", dmode, depth_w, depth_h, depth_frames, span > 0 ? depth_frames / span : 0);
        fprintf(o, "first_frame_after=%.2fs\n", first ? first - t0 : -1);
    }
    if (st) fclose(st);
    if (f_video) fclose(f_video);
    if (f_depth) fclose(f_depth);
    if (f_depth_mm) fclose(f_depth_mm);
    return (video_frames || depth_frames) ? 0 : 1;
}
