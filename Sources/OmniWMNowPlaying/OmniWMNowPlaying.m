// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

#import "OmniWMNowPlaying.h"

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <errno.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

typedef void (*OmniRegister)(dispatch_queue_t);
typedef void (*OmniGetInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*OmniGetPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*OmniGetPID)(dispatch_queue_t, void (^)(int));
typedef Boolean (*OmniSendCommand)(int, CFDictionaryRef);
typedef void (*OmniSetElapsed)(double);

static OmniGetInfo getInfo;
static OmniGetPlaying getPlaying;
static OmniGetPID getPID;
static OmniSendCommand sendCommand;
static OmniSetElapsed setElapsed;
static dispatch_queue_t queue;
static dispatch_source_t reader;
static NSString *lastLine;
static uint64_t lastArtwork;
static BOOL emitInFlight;
static BOOL emitDirty;
static NSMutableData *input;

static void *symbol(void *library, const char *name) {
    return library != NULL ? dlsym(library, name) : NULL;
}

static NSString *constant(void *library, const char *name) {
    CFStringRef *value = symbol(library, name);
    return value != NULL && *value != NULL ? (__bridge NSString *)*value : nil;
}

static uint64_t fingerprint(NSData *data) {
    uint64_t hash = 1469598103934665603ULL;
    const uint8_t *bytes = data.bytes;
    for (NSUInteger index = 0; index < data.length; index++) {
        hash = (hash ^ bytes[index]) * 1099511628211ULL;
    }
    return hash;
}

static void write_line(NSDictionary *payload) {
    if (![NSJSONSerialization isValidJSONObject:payload]) {
        return;
    }
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingSortedKeys error:NULL];
    if (json == nil) {
        return;
    }
    NSDictionary *summaryPayload = payload;
    if (payload[@"artwork"] != nil) {
        NSMutableDictionary *withoutArtwork = [payload mutableCopy];
        [withoutArtwork removeObjectForKey:@"artwork"];
        summaryPayload = withoutArtwork;
    }
    NSData *summaryJSON = summaryPayload == payload
        ? json
        : [NSJSONSerialization dataWithJSONObject:summaryPayload options:NSJSONWritingSortedKeys error:NULL];
    NSString *summaryLine = summaryJSON != nil
        ? [[NSString alloc] initWithData:summaryJSON encoding:NSUTF8StringEncoding]
        : nil;
    if (payload[@"artwork"] == nil && summaryLine != nil && [summaryLine isEqualToString:lastLine]) {
        return;
    }
    if (summaryLine != nil) {
        lastLine = summaryLine;
    }
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void emit(void);

static void finish_emit(void) {
    emitInFlight = NO;
    if (emitDirty) {
        emitDirty = NO;
        emit();
    }
}

static void emit(void) {
    if (emitInFlight) {
        emitDirty = YES;
        return;
    }
    emitInFlight = YES;
    emitDirty = NO;
    @try {
        getInfo(queue, ^(CFDictionaryRef raw) {
            @autoreleasepool {
                @try {
                    NSDictionary *info = [(__bridge NSDictionary *)raw isKindOfClass:[NSDictionary class]]
                        ? [(__bridge NSDictionary *)raw copy]
                        : nil;
                    getPlaying(queue, ^(Boolean playing) {
                        @autoreleasepool {
                            @try {
                                getPID(queue, ^(int pid) {
                                    @autoreleasepool {
                                        @try {
                                            NSMutableDictionary *payload = [NSMutableDictionary dictionary];
                                            payload[@"playing"] = @((BOOL)(playing != 0));
                                            payload[@"pid"] = @(pid);
                                            NSDictionary<NSString *, NSString *> *fields = @{
                                                @"kMRMediaRemoteNowPlayingInfoTitle" : @"title",
                                                @"kMRMediaRemoteNowPlayingInfoArtist" : @"artist",
                                                @"kMRMediaRemoteNowPlayingInfoAlbum" : @"album",
                                                @"kMRMediaRemoteNowPlayingInfoDuration" : @"duration",
                                                @"kMRMediaRemoteNowPlayingInfoElapsedTime" : @"elapsed",
                                                @"kMRMediaRemoteNowPlayingInfoPlaybackRate" : @"rate",
                                                @"kMRMediaRemoteNowPlayingInfoShuffleMode" : @"shuffle",
                                                @"kMRMediaRemoteNowPlayingInfoRepeatMode" : @"repeat"
                                            };
                                            for (NSString *key in fields) {
                                                id value = info[key];
                                                if ([value isKindOfClass:[NSString class]]) {
                                                    payload[fields[key]] = value;
                                                } else if ([value isKindOfClass:[NSNumber class]] &&
                                                           isfinite([(NSNumber *)value doubleValue])) {
                                                    payload[fields[key]] = value;
                                                }
                                            }
                                            id timestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                                            if ([timestamp isKindOfClass:[NSDate class]]) {
                                                double sampledAt = [(NSDate *)timestamp timeIntervalSince1970];
                                                if (isfinite(sampledAt)) {
                                                    payload[@"sampledAt"] = @(sampledAt);
                                                }
                                            }
                                            id artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                                            if ([artwork isKindOfClass:[NSData class]] &&
                                                [(NSData *)artwork length] > 0) {
                                                uint64_t identity = fingerprint(artwork);
                                                payload[@"artworkId"] =
                                                    [NSString stringWithFormat:@"%016llx", identity];
                                                if (identity != lastArtwork) {
                                                    lastArtwork = identity;
                                                    payload[@"artwork"] =
                                                        [(NSData *)artwork base64EncodedStringWithOptions:0];
                                                }
                                            } else {
                                                lastArtwork = 0;
                                            }
                                            write_line(payload);
                                        } @catch (NSException *exception) {
                                            (void)exception;
                                        } @finally {
                                            finish_emit();
                                        }
                                    }
                                });
                            } @catch (NSException *exception) {
                                (void)exception;
                                finish_emit();
                            }
                        }
                    });
                } @catch (NSException *exception) {
                    (void)exception;
                    finish_emit();
                }
            }
        });
    } @catch (NSException *exception) {
        (void)exception;
        finish_emit();
    }
}

static BOOL parse_seek_seconds(NSString *argument, double *outSeconds) {
    NSData *utf8 = [argument dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8 == nil || utf8.length == 0 || memchr(utf8.bytes, '\0', utf8.length) != NULL) {
        return NO;
    }
    const char *raw = argument.UTF8String;
    if (raw == NULL || raw[0] == '\0') {
        return NO;
    }
    char *end = NULL;
    errno = 0;
    double seconds = strtod(raw, &end);
    if (end == raw || *end != '\0' || errno == ERANGE || !isfinite(seconds) || seconds < 0.0) {
        return NO;
    }
    *outSeconds = seconds;
    return YES;
}

static void perform(NSString *line) {
    NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
    NSDictionary<NSString *, NSNumber *> *commands = @{
        @"play" : @0, @"pause" : @1, @"toggle" : @2, @"next" : @4, @"previous" : @5, @"shuffle" : @6, @"repeat" : @7
    };
    NSNumber *command = commands[words.firstObject];
    if (command != nil && words.count == 1) {
        sendCommand(command.intValue, NULL);
    } else if ([words.firstObject isEqualToString:@"seek"] && words.count == 2 && setElapsed != NULL) {
        double seconds = 0.0;
        if (parse_seek_seconds(words[1], &seconds)) {
            setElapsed(seconds);
        }
    }
}

static const NSUInteger OmniNowPlayingMaxInputBytes = 4096;

static void read_input(void) {
    @autoreleasepool {
        static BOOL discardingInputLine = NO;
        uint8_t buffer[512];
        ssize_t count = read(STDIN_FILENO, buffer, sizeof buffer);
        if (count < 0) {
            if (errno == EINTR || errno == EAGAIN) {
                return;
            }
            exit(0);
        }
        if (count == 0) {
            exit(0);
        }
        const uint8_t *bytes = buffer;
        NSUInteger remaining = (NSUInteger)count;
        while (remaining > 0) {
            if (discardingInputLine) {
                const uint8_t *newline = memchr(bytes, '\n', remaining);
                if (newline == NULL) {
                    return;
                }
                discardingInputLine = NO;
                NSUInteger consumed = (NSUInteger)(newline - bytes) + 1;
                bytes += consumed;
                remaining -= consumed;
                continue;
            }
            const uint8_t *newline = memchr(bytes, '\n', remaining);
            if (newline != NULL) {
                NSUInteger segmentLength = (NSUInteger)(newline - bytes);
                if (segmentLength > OmniNowPlayingMaxInputBytes ||
                    input.length > OmniNowPlayingMaxInputBytes - segmentLength) {
                    [input setLength:0];
                } else {
                    NSData *lineData = nil;
                    if (input.length == 0) {
                        lineData = [NSData dataWithBytes:bytes length:segmentLength];
                    } else {
                        [input appendBytes:bytes length:segmentLength];
                        lineData = [input copy];
                        [input setLength:0];
                    }
                    NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
                    if (line != nil) {
                        perform(line);
                    }
                }
                NSUInteger consumed = segmentLength + 1;
                bytes += consumed;
                remaining -= consumed;
            } else {
                if (remaining > OmniNowPlayingMaxInputBytes ||
                    input.length > OmniNowPlayingMaxInputBytes - remaining) {
                    [input setLength:0];
                    discardingInputLine = YES;
                } else {
                    [input appendBytes:bytes length:remaining];
                }
                break;
            }
        }
    }
}

void omni_now_playing_run(void *interpreter, void *code) {
    (void)interpreter;
    (void)code;
    void *library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    OmniRegister registerForNotifications = symbol(library, "MRMediaRemoteRegisterForNowPlayingNotifications");
    getInfo = symbol(library, "MRMediaRemoteGetNowPlayingInfo");
    getPlaying = symbol(library, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getPID = symbol(library, "MRMediaRemoteGetNowPlayingApplicationPID");
    sendCommand = symbol(library, "MRMediaRemoteSendCommand");
    setElapsed = symbol(library, "MRMediaRemoteSetElapsedTime");
    if (registerForNotifications == NULL || getInfo == NULL || getPlaying == NULL || getPID == NULL ||
        sendCommand == NULL) {
        fputs("{\"error\":\"unavailable\"}\n", stdout);
        fflush(stdout);
        exit(1);
    }
    queue = dispatch_queue_create("com.barut.OmniWM.now-playing", DISPATCH_QUEUE_SERIAL);
    reader = queue != NULL ? dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, queue) : NULL;
    if (queue == NULL || reader == NULL) {
        fputs("{\"error\":\"unavailable\"}\n", stdout);
        fflush(stdout);
        exit(1);
    }
    input = [NSMutableData data];
    registerForNotifications(queue);
    const char *names[] = {
        "kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"
    };
    for (size_t index = 0; index < sizeof names / sizeof names[0]; index++) {
        NSString *name = constant(library, names[index]);
        if (name != nil) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                        usingBlock:^(NSNotification *notification) {
                (void)notification;
                dispatch_async(queue, ^{
                    emit();
                });
            }];
        }
    }
    dispatch_source_set_event_handler(reader, ^{
        read_input();
    });
    dispatch_resume(reader);
    dispatch_async(queue, ^{
        emit();
    });
    dispatch_main();
}
