#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "NowPlayingHelper.h"

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetBoolFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void (*MRSetElapsedFn)(double);

static MRGetInfoFn getInfo;
static MRGetBoolFn getPlaying;
static MRGetPIDFn getPID;
static MRSendCommandFn sendCommand;
static MRSetElapsedFn setElapsed;
static dispatch_queue_t queue;
static NSUInteger lastArtHash = 0;
static NSMutableString *inputBuffer;

static void emit(NSDictionary *d) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!json) return;
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void fetch(void) {
    getInfo(queue, ^(NSDictionary *info) {
        getPID(queue, ^(int pid) {
            getPlaying(queue, ^(Boolean playing) {
                NSMutableDictionary *o = [NSMutableDictionary dictionary];
                o[@"playing"] = @(playing);
                o[@"pid"] = @(pid);
                o[@"title"] = info[@"kMRMediaRemoteNowPlayingInfoTitle"] ?: @"";
                o[@"artist"] = info[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
                o[@"album"] = info[@"kMRMediaRemoteNowPlayingInfoAlbum"] ?: @"";
                o[@"duration"] = info[@"kMRMediaRemoteNowPlayingInfoDuration"] ?: @0;
                o[@"elapsed"] = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] ?: @0;
                o[@"rate"] = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] ?: @0;
                NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                o[@"timestamp"] = @(ts ? ts.timeIntervalSince1970 : NSDate.date.timeIntervalSince1970);

                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSUInteger h = art ? art.hash ^ art.length : 0;
                if (h != lastArtHash) {
                    lastArtHash = h;
                    o[@"art"] = art ? [art base64EncodedStringWithOptions:0] : @"";
                }
                emit(o);
            });
        });
    });
}

static void handleCommand(NSString *line) {
    NSArray *parts = [line componentsSeparatedByString:@" "];
    NSString *cmd = parts.firstObject;
    if ([cmd isEqualToString:@"toggle"]) sendCommand(2, nil);
    else if ([cmd isEqualToString:@"next"]) sendCommand(4, nil);
    else if ([cmd isEqualToString:@"prev"]) sendCommand(5, nil);
    else if ([cmd isEqualToString:@"seek"] && parts.count > 1 && setElapsed) setElapsed([parts[1] doubleValue]);
    else if ([cmd isEqualToString:@"refresh"]) fetch();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), queue, ^{ fetch(); });
}

void nowplaying_main(void) {
    @autoreleasepool {
        void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!mr) { fprintf(stderr, "MediaRemote not found\n"); exit(1); }
        getInfo = (MRGetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
        getPlaying = (MRGetBoolFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        getPID = (MRGetPIDFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
        sendCommand = (MRSendCommandFn)dlsym(mr, "MRMediaRemoteSendCommand");
        setElapsed = (MRSetElapsedFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
        MRRegisterFn reg = (MRRegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (!getInfo || !getPlaying || !getPID || !sendCommand || !reg) { fprintf(stderr, "symbols missing\n"); exit(1); }

        queue = dispatch_queue_create("nowplaying", DISPATCH_QUEUE_SERIAL);
        reg(dispatch_get_main_queue());

        NSArray *names = @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                           @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange"];
        for (NSString *n in names) {
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil
                                                        usingBlock:^(NSNotification *note) { fetch(); }];
        }

        // أوامر من التطبيق عبر stdin — ولما ينقفل التطبيق (EOF) نطلع
        inputBuffer = [NSMutableString string];
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, queue);
        dispatch_source_set_event_handler(src, ^{
            char buf[1024];
            ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
            if (n <= 0) exit(0);
            [inputBuffer appendString:[[NSString alloc] initWithBytes:buf length:n encoding:NSUTF8StringEncoding] ?: @""];
            NSRange r;
            while ((r = [inputBuffer rangeOfString:@"\n"]).location != NSNotFound) {
                NSString *line = [inputBuffer substringToIndex:r.location];
                [inputBuffer deleteCharactersInRange:NSMakeRange(0, r.location + 1)];
                handleCommand([line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
            }
        });
        dispatch_resume(src);

        fetch();
        [[NSRunLoop mainRunLoop] run];
    }
}
