// Pont « À l'écoute » système (MediaRemote), chargé par /usr/bin/perl, seul autorisé à lire MediaRemote
// depuis macOS 15.4. Écrit une ligne JSON par changement sur stdout, lit des commandes sur stdin.
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <dlfcn.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*GetPIDFn)(dispatch_queue_t, void (^)(int));
typedef void (*GetPlayingFn)(dispatch_queue_t, void (^)(BOOL));
typedef void (*RegisterFn)(dispatch_queue_t);
typedef Boolean (*SendCmdFn)(int, NSDictionary *);
typedef void (*SetElapsedFn)(double);

static GetInfoFn getInfo; static GetPIDFn getPID; static GetPlayingFn getPlaying;
static SendCmdFn sendCmd; static SetElapsedFn setElapsed;
static NSString *lastArtworkKey = nil;
static dispatch_source_t debounce = nil;

static void emit(NSDictionary *d) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!j) return;
    fwrite(j.bytes, 1, j.length, stdout); fputc('\n', stdout); fflush(stdout);
}

static id clean(id v) {
    if ([v isKindOfClass:[NSDate class]]) return @([(NSDate *)v timeIntervalSince1970]);
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]]) return v;
    return nil;
}

static void refresh(void) {
    getPID(dispatch_get_main_queue(), ^(int pid) {
        getPlaying(dispatch_get_main_queue(), ^(BOOL playing) {
            getInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"type"] = @"info";
                out[@"pid"] = @(pid);
                out[@"playing"] = @(playing);
                NSRunningApplication *app = pid > 0 ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid] : nil;
                if (app.bundleIdentifier) out[@"bundle"] = app.bundleIdentifier;
                if (app.localizedName) out[@"appName"] = app.localizedName;
                NSDictionary *keys = @{
                    @"kMRMediaRemoteNowPlayingInfoTitle": @"title",
                    @"kMRMediaRemoteNowPlayingInfoArtist": @"artist",
                    @"kMRMediaRemoteNowPlayingInfoAlbum": @"album",
                    @"kMRMediaRemoteNowPlayingInfoDuration": @"duration",
                    @"kMRMediaRemoteNowPlayingInfoElapsedTime": @"elapsed",
                    @"kMRMediaRemoteNowPlayingInfoPlaybackRate": @"rate",
                    @"kMRMediaRemoteNowPlayingInfoTimestamp": @"timestamp",
                    @"kMRMediaRemoteNowPlayingInfoContentItemIdentifier": @"itemID",
                    @"kMRMediaRemoteNowPlayingInfoMediaType": @"mediaType",
                    @"kMRMediaRemoteNowPlayingInfoArtworkIdentifier": @"artworkID",
                };
                for (NSString *k in keys) { id v = clean(info[k]); if (v) out[keys[k]] = v; }
                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSString *artKey = [NSString stringWithFormat:@"%@|%@|%lu", out[@"artworkID"] ?: @"", out[@"title"] ?: @"", (unsigned long)art.length];
                if (art.length > 0 && ![artKey isEqualToString:lastArtworkKey]) {
                    out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                    lastArtworkKey = artKey;
                } else if (art.length == 0) {
                    lastArtworkKey = nil;
                }
                out[@"hasArtwork"] = @(art.length > 0);
                emit(out);
            });
        });
    });
}

static void scheduleRefresh(void) {
    if (debounce) dispatch_source_cancel(debounce);
    debounce = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(debounce, dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(debounce, ^{ refresh(); });
    dispatch_resume(debounce);
}

static void handleCommand(NSString *line) {
    NSArray *p = [line componentsSeparatedByString:@" "];
    NSString *c = p.firstObject;
    // Commandes MediaRemote : 0 play, 1 pause, 2 toggle, 4 next, 5 previous.
    if ([c isEqualToString:@"play"]) sendCmd(0, nil);
    else if ([c isEqualToString:@"pause"]) sendCmd(1, nil);
    else if ([c isEqualToString:@"toggle"]) sendCmd(2, nil);
    else if ([c isEqualToString:@"next"]) sendCmd(4, nil);
    else if ([c isEqualToString:@"previous"]) sendCmd(5, nil);
    else if ([c isEqualToString:@"seek"] && p.count > 1) setElapsed([p[1] doubleValue]);
    else if ([c isEqualToString:@"get"]) { lastArtworkKey = nil; refresh(); return; }
    scheduleRefresh();
}

void di_nowplaying_run(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!h) { emit(@{@"type": @"error", @"message": @"MediaRemote introuvable"}); return; }
    getInfo = (GetInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    getPID = (GetPIDFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
    getPlaying = (GetPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    sendCmd = (SendCmdFn)dlsym(h, "MRMediaRemoteSendCommand");
    setElapsed = (SetElapsedFn)dlsym(h, "MRMediaRemoteSetElapsedTime");
    RegisterFn reg = (RegisterFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getPID || !getPlaying || !sendCmd || !reg) { emit(@{@"type": @"error", @"message": @"symboles absents"}); return; }
    reg(dispatch_get_main_queue());
    for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                          @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange"]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) { scheduleRefresh(); }];
    }
    // Commandes sur stdin ; fin de stdin = l'app s'est arrêtée → on quitte.
    dispatch_queue_t q = dispatch_queue_create("stdin", DISPATCH_QUEUE_SERIAL);
    dispatch_async(q, ^{
        char buf[512];
        while (fgets(buf, sizeof buf, stdin)) {
            NSString *line = [[NSString stringWithUTF8String:buf] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            dispatch_async(dispatch_get_main_queue(), ^{ handleCommand(line); });
        }
        exit(0);
    });
    emit(@{@"type": @"ready"});
    refresh();
    // Filet de sécurité peu fréquent (position, apps qui notifient mal).
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), 20 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(t, ^{ refresh(); });
    dispatch_resume(t);
    [[NSRunLoop mainRunLoop] run];
}
