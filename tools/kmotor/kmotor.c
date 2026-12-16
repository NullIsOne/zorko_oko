// kmotor: check the Kinect tilt motor, LED and accelerometer (motor subdevice only).
// On 1473 and Kinect for Windows the motor lives behind the audio device, so libfreenect
// uploads audios.bin first (from ~/.libfreenect).
//
// Usage: kmotor [tries]
// Build: clang -O2 -o kmotor kmotor.c $(pkg-config --cflags --libs libfreenect)

#include <libfreenect.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static void report(freenect_device *dev, const char *what) {
    freenect_update_tilt_state(dev);
    freenect_raw_tilt_state *st = freenect_get_tilt_state(dev);
    double ax, ay, az;
    freenect_get_mks_accel(st, &ax, &ay, &az);
    printf("%-14s angle=%5.1f status=%d accel=[%5.2f %5.2f %5.2f]\n", what,
           freenect_get_tilt_degs(st), st->tilt_status, ax, ay, az);
    fflush(stdout);
}

int main(int argc, char **argv) {
    int tries = argc > 1 ? atoi(argv[1]) : 3;
    for (int t = 1; t <= tries; t++) {
        freenect_context *ctx;
        if (freenect_init(&ctx, NULL) < 0) { printf("try %d: freenect_init failed\n", t); continue; }
        freenect_set_log_level(ctx, FREENECT_LOG_WARNING);
        // On 1473 the motor is found through the camera's audio sibling, so open both.
        freenect_select_subdevices(ctx, FREENECT_DEVICE_MOTOR | FREENECT_DEVICE_CAMERA);
        freenect_device *dev;
        if (freenect_num_devices(ctx) < 1 || freenect_open_device(ctx, &dev, 0) < 0) {
            printf("try %d: could not open motor\n", t);
            fflush(stdout);
            freenect_shutdown(ctx);
            sleep(1);
            continue;
        }
        printf("try %d: motor opened\n", t);
        report(dev, "start");
        const freenect_led_options leds[] = {LED_GREEN, LED_RED, LED_YELLOW, LED_BLINK_GREEN};
        for (int i = 0; i < 4; i++) {
            int r = freenect_set_led(dev, leds[i]);
            printf("led %d -> %s\n", leds[i], r < 0 ? "error" : "ok");
            fflush(stdout);
            usleep(700000);
        }
        const double angles[] = {15, -15, 0};
        for (int i = 0; i < 3; i++) {
            int r = freenect_set_tilt_degs(dev, angles[i]);
            printf("tilt %+.0f -> %s\n", angles[i], r < 0 ? "error" : "ok");
            fflush(stdout);
            sleep(2);
            char label[32];
            snprintf(label, sizeof label, "after %+.0f", angles[i]);
            report(dev, label);
        }
        freenect_set_led(dev, LED_GREEN);
        freenect_close_device(dev);
        freenect_shutdown(ctx);
        return 0;
    }
    return 1;
}
