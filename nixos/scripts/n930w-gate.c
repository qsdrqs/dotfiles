// n930w-gate: raise the NexiGo N930W RGB frame rate while its IR emitter strobes.
//
// Background
//   With the emitter active, firmware KQNC777_08 runs a repeating cycle of four
//   frame slots and passes RGB frames in one of them (7.5 fps). Which slots pass
//   is given by one row of a table in flash; the number of the row in use is a
//   byte in camera RAM. Row 0x4E passes RGB in three slots out of four
//   (22.5 fps) and keeps white balance converging.
//
// What this program does
//   1. Opens the RGB video node and checks through sysfs that it is the N930W.
//   2. While nothing streams, reads flash and checks the firmware build and
//      every table byte it relies on. Flash is only read. A mismatch ends the
//      program before anything is written.
//   3. Waits for an IR stream. When the firmware reports that the emitter
//      schedule is running with the stock rows and the RGB format is 640x480
//      YUYV, writes the row number into RAM (one byte) and reads it back.
//   4. Keeps polling while the IR stream runs and writes again if the firmware
//      has returned to the stock row. The firmware does that by itself at every
//      scheduler start, so there is nothing to undo at exit.
//
// Output
//   One JSON object per line on stdout; "t" is CLOCK_MONOTONIC in seconds.
//     verified     a flash block matched; value = its address
//     ready        all checks passed; value = process id
//     ir_alt       IR interface alternate setting changed; value = new setting
//     15c3         scheduler mode byte changed; value = new byte
//     15c4         RGB row byte changed; value = new byte
//     15c5         IR row byte, read before a write; value = the byte
//     write        row written; "t" and "end" bracket the USB request
//     readback     RGB row byte read after the write
//     format_skip  RGB format is not 640x480 YUYV; this IR stream is left alone
//     xu_error     a camera request failed; value = extension-unit selector
//     stop         leaving the main loop; value = signal number
//
// The command line and the error messages call the row number a "selector".
// The code says "row" to keep it apart from UVC extension-unit selectors.
//
// cc -O2 -Wall -Wextra n930w-gate.c -o n930w-gate
// Foreground only. The streaming client owns mode selection and teardown.
#define _GNU_SOURCE
#include <err.h>
#include <fcntl.h>
#include <linux/usb/video.h>
#include <linux/uvcvideo.h>
#include <linux/videodev2.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <time.h>
#include <unistd.h>

// ---------------------------------------------------------------------------
// Camera constants
// ---------------------------------------------------------------------------

// USB interfaces of the camera. An interface streams while its alternate
// setting is non-zero.
enum { INTERFACE_COUNT = 4, IR_STREAM_INTERFACE = 3 };

// UVC extension unit that exposes firmware memory.
enum {
    XU_UNIT = 3,
    XU_RAM = 1,   // selector 1: one RAM byte per request
    XU_FLASH = 6, // selector 6: flash access
};
enum { RAM_PAYLOAD = 4, FLASH_PAYLOAD = 64 };

// RAM request payload: address low, address high, value, kind.
enum { RAM_KIND_WRITE = 0x00, RAM_KIND_READ = 0xff };

// Flash request payload: start (4 bytes, little endian), direction, chunk
// length, end (4 bytes, little endian), then two fixed bytes. Only the read
// direction is ever sent.
enum { FLASH_DIRECTION_READ = 0x80, FLASH_FIXED_0 = 0x0b, FLASH_FIXED_1 = 0x01 };

// RAM bytes. No other address is ever requested.
enum {
    RAM_SCHEDULER_MODE = 0x15c3, // SCHEDULER_MODE_EMITTER while the emitter schedule runs
    RAM_RGB_ROW = 0x15c4,        // table row used for RGB; the only byte written
    RAM_IR_ROW = 0x15c5,         // table row used for IR; must be the stock row
};
enum { SCHEDULER_MODE_EMITTER = 2, STOCK_ROW = 1, DEFAULT_ROW = 0x4e };

// Flash layout of firmware KQNC777_08.
enum {
    FLASH_BUILD = 0x0148,       // 24 bytes; the build string is the last 12
    FLASH_TABLES = 0x4af5,      // eight schedule tables of 6 bytes each
    FLASH_TABLES_NEXT = 0x4b35, // the 38 bytes after the first 64 table bytes
};
static const char FIRMWARE_BUILD[] = "KQNC777_08  ";

// The eight stock schedule tables. Each has three bytes for emitter-off and
// three for emitter-on operation; in a mask, bit n set means "slot n".
static const uint8_t STOCK_TABLES[48] = {
    3, 3, 3, 0x11, 1, 0x11, // slots that pass RGB
    3, 3, 3, 0x15, 1, 0x15, // slots that pass IR
    2, 2, 2, 8,    0, 0,    // slots that update white balance
    0, 0, 0, 0,    0, 0,
    2, 2, 2, 10,   0, 0,
    0, 0, 0, 2,    0, 0,
    0, 0, 0, 12,   0, 12,
    0, 0, 0, 4,    0, 4, // slots that fire the emitter
};

// Three bytes at 0x4b58 that must be present after the tables.
static const uint8_t TABLES_NEXT_EXPECTED[3] = {0xff, 0x00, 0x1e};
enum { TABLES_NEXT_EXPECTED_OFFSET = 35 };

// A row selects, in every table, the entry at offset (3 * row) & 0xff. The
// rows below are the ones this program accepts, each with the two flash bytes
// it must resolve to in steady emitter-on operation.
enum { ROW_ENTRY_LENGTH = 13, ROW_ENTRY_WB_OFFSET = 12 };
struct supported_row {
    uint8_t row;
    uint8_t rgb_pass_mask;  // entry in the first table
    uint8_t wb_update_mask; // entry in the third table, 12 bytes further on
};
static const struct supported_row SUPPORTED_ROWS[] = {
    {0x01, 0x11, 0x08}, // stock: RGB in one slot of four
    {0x21, 0xff, 0x08}, // RGB in every slot
    {0x45, 0xf0, 0x4e},
    {0x4e, 0x5a, 0x17}, // default: RGB in three slots of four
    {0x73, 0xf0, 0x1e},
    {0x9a, 0xe5, 0xea},
    {0xc9, 0xf2, 0x0a},
};

// Polling intervals.
static const double POLL_SOON_SECONDS = 0.015; // wanted row not active yet
static const double POLL_LATER_SECONDS = 0.2;  // wanted row active
enum { IDLE_SLEEP_MICROSECONDS = 10000 };

// ---------------------------------------------------------------------------
// Process state
// ---------------------------------------------------------------------------

static int rgb_fd;                          // RGB video node
static int alt_setting_fd[INTERFACE_COUNT]; // sysfs bAlternateSetting files
static volatile sig_atomic_t stop_signal;   // non-zero once a signal asked to stop

static void on_signal(int sig) { stop_signal = sig; }

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

static void log_event(const char *op, int value) {
    printf("{\"t\":%.6f,\"op\":\"%s\",\"value\":%d}\n", now(), op, value);
}

// ---------------------------------------------------------------------------
// Device identity and stream state (sysfs only, no USB traffic)
// ---------------------------------------------------------------------------

// Exit unless the sysfs attribute `path` below `dir` reads exactly `want`.
static void require_attribute(int dir, const char *path, const char *want) {
    int fd = openat(dir, path, O_RDONLY | O_CLOEXEC);
    char text[32];
    if (fd < 0 || read(fd, text, sizeof text - 1) != (ssize_t)strlen(want) ||
        memcmp(text, want, strlen(want)))
        errx(1, "Unexpected USB attribute: %s", path);
    close(fd);
}

// Open the RGB node, lock it so that only one instance runs, confirm that it
// is the capture node of an N930W with the expected firmware revision, and
// open the alternate-setting attribute of each interface.
static void open_camera(const char *node) {
    struct stat st;
    rgb_fd = open(node, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (rgb_fd < 0 || fstat(rgb_fd, &st) || !S_ISCHR(st.st_mode) ||
        flock(rgb_fd, LOCK_EX | LOCK_NB))
        err(1, "RGB node");

    char node_sysfs[128];
    snprintf(node_sysfs, sizeof node_sysfs, "/sys/dev/char/%u:%u", major(st.st_rdev),
             minor(st.st_rdev));
    // A failed open is reported by the first require_attribute call.
    int dir = open(node_sysfs, O_DIRECTORY | O_RDONLY);
    require_attribute(dir, "index", "0\n");
    require_attribute(dir, "device/bInterfaceNumber", "00\n");
    require_attribute(dir, "device/../idVendor", "2b7e\n");
    require_attribute(dir, "device/../idProduct", "c569\n");
    require_attribute(dir, "device/../bcdDevice", "0007\n");
    close(dir);

    char usb_link[160];
    snprintf(usb_link, sizeof usb_link, "%s/device/..", node_sysfs);
    char *usb = realpath(usb_link, NULL);
    if (!usb)
        err(1, "USB path");
    const char *usb_name = strrchr(usb, '/') + 1;
    for (int interface = 0; interface < INTERFACE_COUNT; ++interface) {
        char path[512];
        snprintf(path, sizeof path, "%s/%s:1.%d/bAlternateSetting", usb, usb_name, interface);
        alt_setting_fd[interface] = open(path, O_RDONLY | O_CLOEXEC);
        if (alt_setting_fd[interface] < 0)
            err(1, "%s", path);
    }
    free(usb);
}

static int alt_setting(int interface) {
    char text[16] = {0};
    int value;
    if (pread(alt_setting_fd[interface], text, sizeof text - 1, 0) <= 0 ||
        sscanf(text, "%d", &value) != 1 || value < 0)
        errx(1, "Cannot read interface %d", interface);
    return value;
}

static bool camera_is_idle(void) {
    for (int interface = 0; interface < INTERFACE_COUNT; ++interface)
        if (alt_setting(interface))
            return false;
    return true;
}

static bool ir_stream_running(void) { return alt_setting(IR_STREAM_INTERFACE) != 0; }

// ---------------------------------------------------------------------------
// Firmware access through the extension unit
// ---------------------------------------------------------------------------

// Send one extension-unit request. Any failure ends the program.
static void xu_query(int selector, int request, uint8_t *payload, unsigned size) {
    // Flash is only accessed while no interface streams.
    if (selector == XU_FLASH && !camera_is_idle())
        errx(1, "Streaming during build check");
    struct uvc_xu_control_query query = {
        .unit = XU_UNIT, .selector = selector, .query = request, .size = size, .data = payload};
    if (ioctl(rgb_fd, UVCIOC_CTRL_QUERY, &query)) {
        log_event("xu_error", selector);
        err(1, "XU selector %d", selector);
    }
}

// Read `length` bytes of flash at `address` into `out`. One request returns
// at most one payload, so `length` must not exceed FLASH_PAYLOAD.
static void flash_read(unsigned address, unsigned length, uint8_t out[FLASH_PAYLOAD]) {
    unsigned end = address + length;
    uint8_t request[FLASH_PAYLOAD] = {
        address & 0xff, address >> 8, 0, 0, FLASH_DIRECTION_READ, length,
        end & 0xff,     end >> 8,     0, 0, FLASH_FIXED_0,        FLASH_FIXED_1};
    xu_query(XU_FLASH, UVC_SET_CUR, request, FLASH_PAYLOAD);
    xu_query(XU_FLASH, UVC_GET_CUR, out, FLASH_PAYLOAD);
}

// Read one RAM byte. The reply repeats the address; a reply for another
// address is discarded and the read repeated.
static int ram_read(unsigned address) {
    if (address != RAM_SCHEDULER_MODE && address != RAM_RGB_ROW && address != RAM_IR_ROW)
        errx(1, "Invalid register");
    for (int attempt = 0; attempt <= 3; ++attempt) {
        uint8_t payload[RAM_PAYLOAD] = {address & 0xff, address >> 8, 0, RAM_KIND_READ};
        xu_query(XU_RAM, UVC_SET_CUR, payload, RAM_PAYLOAD);
        xu_query(XU_RAM, UVC_GET_CUR, payload, RAM_PAYLOAD);
        if (payload[0] == (address & 0xff) && payload[1] == address >> 8)
            return payload[2];
    }
    errx(1, "Unexpected register response");
}

// The only write this program performs: one byte, the RGB row.
static void write_rgb_row(unsigned row) {
    uint8_t payload[RAM_PAYLOAD] = {RAM_RGB_ROW & 0xff, RAM_RGB_ROW >> 8, row, RAM_KIND_WRITE};
    double begin = now();
    xu_query(XU_RAM, UVC_SET_CUR, payload, RAM_PAYLOAD);
    printf("{\"op\":\"write\",\"t\":%.6f,\"end\":%.6f,\"value\":%u}\n", begin, now(), row);
}

// ---------------------------------------------------------------------------
// Checks before any write
// ---------------------------------------------------------------------------

static const struct supported_row *find_supported_row(unsigned row) {
    for (size_t i = 0; i < sizeof SUPPORTED_ROWS / sizeof SUPPORTED_ROWS[0]; ++i)
        if (SUPPORTED_ROWS[i].row == row)
            return &SUPPORTED_ROWS[i];
    return NULL;
}

// Exit unless the extension unit reports `expected` as the payload size of
// `selector`.
static void require_payload_size(int selector, unsigned expected, const char *message) {
    uint8_t size[2];
    xu_query(selector, UVC_GET_LEN, size, 2);
    if (size[0] != expected || size[1])
        errx(1, "%s", message);
}

// Confirm that the camera runs the firmware this program was written for:
// the build string, the stock schedule tables and the entry `row` selects.
// Must be called while the camera is idle.
static void verify_firmware(unsigned row) {
    const struct supported_row *wanted = find_supported_row(row);
    if (!wanted)
        errx(2, "Unsupported selector");

    require_payload_size(XU_RAM, RAM_PAYLOAD, "XU1 length");
    require_payload_size(XU_FLASH, FLASH_PAYLOAD, "XU6 length");

    uint8_t block[FLASH_PAYLOAD];

    flash_read(FLASH_BUILD, 24, block);
    if (memcmp(block + 12, FIRMWARE_BUILD, 12))
        errx(1, "Unexpected firmware block %u", 0u);
    log_event("verified", FLASH_BUILD);

    flash_read(FLASH_TABLES, 64, block);
    if (memcmp(block, STOCK_TABLES, sizeof STOCK_TABLES))
        errx(1, "Unexpected firmware block %u", 1u);
    log_event("verified", FLASH_TABLES);

    flash_read(FLASH_TABLES_NEXT, 38, block);
    if (memcmp(block + TABLES_NEXT_EXPECTED_OFFSET, TABLES_NEXT_EXPECTED,
               sizeof TABLES_NEXT_EXPECTED))
        errx(1, "Unexpected firmware block %u", 2u);
    log_event("verified", FLASH_TABLES_NEXT);

    unsigned entry = FLASH_TABLES + ((3 * row) & 0xff);
    flash_read(entry, ROW_ENTRY_LENGTH, block);
    if (block[0] != wanted->rgb_pass_mask || block[ROW_ENTRY_WB_OFFSET] != wanted->wb_update_mask)
        errx(1, "Unexpected gate/CA for selector %02x", row);
    log_event("verified", entry);
}

// True if the RGB node is set to 640x480 YUYV, the only format the default
// row was validated with. Otherwise logs the format and returns false.
static bool rgb_format_is_supported(void) {
    struct v4l2_format format = {.type = V4L2_BUF_TYPE_VIDEO_CAPTURE};
    if (ioctl(rgb_fd, VIDIOC_G_FMT, &format))
        err(1, "VIDIOC_G_FMT");
    const struct v4l2_pix_format *pix = &format.fmt.pix;
    unsigned fourcc = pix->pixelformat;
    if (fourcc == V4L2_PIX_FMT_YUYV && pix->width == 640 && pix->height == 480)
        return true;
    printf("{\"t\":%.6f,\"op\":\"format_skip\",\"fourcc\":\"%c%c%c%c\","
           "\"width\":%u,\"height\":%u}\n",
           now(), fourcc & 255, (fourcc >> 8) & 255, (fourcc >> 16) & 255, fourcc >> 24,
           pix->width, pix->height);
    return false;
}

// ---------------------------------------------------------------------------
// One poll while an IR stream runs
// ---------------------------------------------------------------------------

enum poll_result {
    POLL_SOON,    // wanted row not active yet: poll again after POLL_SOON_SECONDS
    POLL_LATER,   // wanted row active: poll again after POLL_LATER_SECONDS
    POLL_GIVE_UP, // unsupported RGB format: leave this IR stream alone
};

// RAM values last seen during the current IR stream, -1 if none. They only
// decide whether a value is logged again.
struct seen {
    int scheduler_mode;
    int rgb_row;
};

// Look at the firmware state once and write the wanted row if, and only if,
// all of the following hold at that moment:
//   - the emitter schedule is running and the IR stream is still up,
//   - RGB and IR both use the stock row,
//   - no stop was requested,
//   - the RGB format is supported.
static enum poll_result poll_camera(struct seen *seen, unsigned wanted_row) {
    int mode = ram_read(RAM_SCHEDULER_MODE);
    if (mode != seen->scheduler_mode)
        log_event("15c3", mode);
    seen->scheduler_mode = mode;

    if (mode != SCHEDULER_MODE_EMITTER || !ir_stream_running()) {
        seen->rgb_row = -1;
        return POLL_SOON;
    }

    int rgb_row = ram_read(RAM_RGB_ROW);
    if (rgb_row != seen->rgb_row)
        log_event("15c4", rgb_row);
    seen->rgb_row = rgb_row;
    if (rgb_row != STOCK_ROW && rgb_row != (int)wanted_row)
        errx(1, "Unexpected active RGB row");
    if (rgb_row == (int)wanted_row)
        return POLL_LATER;

    // The stock row is active and another row is wanted.
    if (!ir_stream_running())
        return POLL_SOON;
    int ir_row = ram_read(RAM_IR_ROW);
    log_event("15c5", ir_row);
    if (ir_row != STOCK_ROW)
        errx(1, "Unexpected active IR row");

    // The stream may have stopped during the reads above: check again.
    if (ram_read(RAM_SCHEDULER_MODE) != SCHEDULER_MODE_EMITTER || !ir_stream_running() ||
        stop_signal)
        return POLL_SOON;
    if (!rgb_format_is_supported())
        return POLL_GIVE_UP;

    write_rgb_row(wanted_row);
    int readback = ram_read(RAM_RGB_ROW);
    log_event("readback", readback);
    seen->rgb_row = readback;
    if (readback != (int)wanted_row)
        errx(1, "Gate write did not stick");
    return POLL_LATER;
}

// ---------------------------------------------------------------------------
// Main loop
// ---------------------------------------------------------------------------

static unsigned parse_row(const char *text) {
    char *end;
    unsigned long value = strtoul(text, &end, 16);
    if (end == text || *end || value > 255)
        errx(2, "Invalid hex selector");
    return value;
}

int main(int argc, char **argv) {
    if (argc > 3)
        errx(2, "usage: n930w-gate [/dev/video0 [hex-selector]]");
    unsigned wanted_row = argc == 3 ? parse_row(argv[2]) : DEFAULT_ROW;

    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    signal(SIGHUP, on_signal);

    open_camera(argc >= 2 ? argv[1] : "/dev/video0");
    while (!stop_signal && !camera_is_idle())
        usleep(IDLE_SLEEP_MICROSECONDS);
    if (stop_signal)
        return 0;
    verify_firmware(wanted_row);
    log_event("ready", getpid());

    int last_ir_alt = -1;
    struct seen seen = {-1, -1};
    bool gave_up = false; // unsupported RGB format during the current IR stream
    double next_poll = 0;

    while (!stop_signal && !ferror(stdout)) {
        int ir_alt = alt_setting(IR_STREAM_INTERFACE);
        if (ir_alt != last_ir_alt) {
            // An IR stream started or stopped: start from a clean slate.
            log_event("ir_alt", ir_alt);
            last_ir_alt = ir_alt;
            seen = (struct seen){-1, -1};
            gave_up = false;
            next_poll = 0;
        }

        if (ir_alt && !gave_up && now() >= next_poll) {
            double started = now();
            switch (poll_camera(&seen, wanted_row)) {
            case POLL_SOON:
                next_poll = started + POLL_SOON_SECONDS;
                break;
            case POLL_LATER:
                next_poll = started + POLL_LATER_SECONDS;
                break;
            case POLL_GIVE_UP:
                gave_up = true;
                break;
            }
        }

        if (stop_signal)
            break;
        if (!ir_alt || gave_up) {
            usleep(IDLE_SLEEP_MICROSECONDS);
            continue;
        }
        double remaining = next_poll - now();
        if (remaining > 0.010)
            usleep(IDLE_SLEEP_MICROSECONDS);
        else if (remaining > 0)
            usleep((useconds_t)(remaining * 1e6));
    }

    log_event("stop", stop_signal);
    return ferror(stdout) != 0;
}
