// The studio's window. Rune draws it, in a library of its own (`studio/`) that is only loaded when a
// window is asked for: rendering, exports and the MCP server do without it.
//
// The window runs on the main thread, the studio on another one. What each has to say waits in the
// library: `take` gives the studio the oldest thing done in the window, `show` replaces what the
// window has to draw.
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static struct {
    uint64_t (*run)(const uint8_t *, size_t);
    uint64_t (*take)(uint8_t *, size_t, uint64_t);
    void (*show)(const uint8_t *, size_t);
    void (*picture)(void *, uint64_t);
    void (*gone)(void);
} face;

uint64_t pb_face_open(const uint8_t *path, size_t len, uint8_t *err, size_t cap) {
    @autoreleasepool {
        NSString *p = [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding];
        void *lib = p ? dlopen(p.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL) : NULL;
        if (lib) {
            face.run = dlsym(lib, "pbs_run");
            face.take = dlsym(lib, "pbs_take");
            face.show = dlsym(lib, "pbs_show");
            face.picture = dlsym(lib, "pbs_picture");
            face.gone = dlsym(lib, "pbs_gone");
            if (face.run && face.take && face.show && face.picture && face.gone) return 0;
        }
        const char *why = lib ? "it is not the studio's library" : dlerror();
        size_t n = MIN(strlen(why), cap);
        memcpy(err, why, n);
        return n;
    }
}

uint64_t pb_face_run(const uint8_t *title, size_t n) { return face.run(title, n); }

// Bytes of the next thing done in the window, 0 when nothing came within `wait_ns`.
// Without a window, only waits.
uint64_t pb_face_take(uint8_t *out, size_t cap, uint64_t wait_ns) {
    if (face.take) return face.take(out, cap, wait_ns);
    struct timespec t = {(time_t)(wait_ns / 1000000000u), (long)(wait_ns % 1000000000u)};
    nanosleep(&t, NULL);
    return 0;
}

void pb_face_show(const uint8_t *json, size_t n) { face.show(json, n); }

// Hands over a buffer of `pb_engine_picture`.
void pb_face_picture(uint64_t buffer, uint64_t id) {
    CVPixelBufferRef b = (CVPixelBufferRef)(uintptr_t)buffer;
    if (!b) return;
    face.picture(b, id);
    CVPixelBufferRelease(b);
}

// The studio has put its things away: the window may let the process end.
void pb_face_gone(void) { face.gone(); }

// The folder of the program itself, links followed, for what is installed beside it.
uint64_t pb_face_home(uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSString *p = NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath.stringByDeletingLastPathComponent;
        const char *c = p.fileSystemRepresentation;
        size_t n = c ? strlen(c) : 0;
        if (!n || n > cap) return 0;
        memcpy(out, c, n);
        return n;
    }
}

// Opened from the Finder, an application starts in `/` and without the shell's PATH. Its films are
// those of the project it was built in when it still lies there, otherwise a folder of its own in
// Movies, begun with the films it brings. Bytes of the error message, 0 when there is a folder.
uint64_t pb_face_settle(uint8_t *err, size_t cap) {
    @autoreleasepool {
        NSBundle *app = NSBundle.mainBundle;
        NSFileManager *fm = NSFileManager.defaultManager;
        if (![app.bundlePath.pathExtension isEqual:@"app"] || ![fm.currentDirectoryPath isEqual:@"/"]) return 0;
        NSString *path = NSProcessInfo.processInfo.environment[@"PATH"] ?: @"/usr/bin:/bin";
        setenv("PATH", [path stringByAppendingString:@":/opt/homebrew/bin:/usr/local/bin"].UTF8String, 1);
        for (NSString *p = app.bundlePath.stringByDeletingLastPathComponent; p.length > 1; p = p.stringByDeletingLastPathComponent) {
            if ([fm fileExistsAtPath:[p stringByAppendingPathComponent:@"shaders/pblood.metal"]] && [fm fileExistsAtPath:[p stringByAppendingPathComponent:@"films"]]) {
                if ([fm changeCurrentDirectoryPath:p]) return 0;
            }
        }
        NSError *e = nil;
        NSString *own = [NSSearchPathForDirectoriesInDomains(NSMoviesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"Procedural Blood"];
        BOOL ok = own && [fm createDirectoryAtPath:own withIntermediateDirectories:YES attributes:nil error:&e];
        for (NSString *d in @[ @"films", @"looks" ]) {
            NSString *to = [own stringByAppendingPathComponent:d];
            if (ok && ![fm fileExistsAtPath:to]) ok = [fm copyItemAtPath:[app.resourcePath stringByAppendingPathComponent:d] toPath:to error:&e];
        }
        if (ok && [fm changeCurrentDirectoryPath:own]) return 0;
        const char *why = (e.localizedDescription ?: @"cannot use the Movies folder").UTF8String;
        size_t n = MIN(strlen(why), cap);
        memcpy(err, why, n);
        return n;
    }
}
