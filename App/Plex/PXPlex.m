// Jellyfin client facade. The screens were written against the Plex client
// (plex.tv linking, home users, one or more servers); there is exactly one
// Jellyfin server and one user here, so this class keeps the same API and
// adapts it: Quick Connect for linking, a single synthetic server, and the
// Jellyfin user configuration as the "account profile".
// All completion blocks are called on the main queue.

#import "PXPlex.h"
#import "PXLocalize.h"
#import "PXSettings.h"
#import "PXLog.h"
#import "PXItem.h"
#import "PXServer.h"
#import "JFClient.h"
#import "JFModel.h"

NSString *const PXSelectedServersDidChange = @"PXSelectedServersDidChange";
NSString *const PXHomeUserDidChange = @"PXHomeUserDidChange";

NSString *PXEncode(NSString *s) {
    return (__bridge_transfer NSString *)CFURLCreateStringByAddingPercentEscapes(
        NULL, (__bridge CFStringRef)(s ?: @""), NULL, CFSTR("!*'();:@&=+$,/?%#[] "), kCFStringEncodingUTF8);
}

@interface PXPlex ()
@property (nonatomic, strong) PXServer *server;
@property (nonatomic, strong) NSArray *homeUserCache;
@end

@implementation PXPlex

+ (instancetype)shared {
    static PXPlex *p;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ p = [PXPlex new]; });
    return p;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSDictionary *cached = PXSettingGet(@"jf.homeUser");
        if ([cached isKindOfClass:[NSDictionary class]]) _homeUserCache = @[ cached ];
    }
    return self;
}

#pragma mark - State

- (BOOL)isLinked { return [JFClient shared].authenticated; }
- (BOOL)hasServer { return [JFClient shared].configured; }

- (NSString *)serverName {
    JFClient *c = [JFClient shared];
    if (c.serverName.length) return c.serverName;
    NSString *u = c.serverURL;
    if (!u.length) return nil;
    NSURL *url = [NSURL URLWithString:u];
    return url.host ?: u;
}

#pragma mark - Account profile

// Maps the Jellyfin UserConfiguration to the keys PXTrackPrefs reads.
- (NSDictionary *)accountProfile {
    static BOOL refreshed;
    if (!refreshed && self.isLinked) { refreshed = YES; [self refreshAccountProfile]; }
    NSDictionary *p = PXSettingGet(@"jf.accountProfile");
    return [p isKindOfClass:[NSDictionary class]] ? p : @{};
}

- (void)refreshAccountProfile {
    if (!self.isLinked) return;
    [[JFClient shared] fetchCurrentUser:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *cfg = [json[@"Configuration"] isKindOfClass:[NSDictionary class]] ? json[@"Configuration"] : @{};
        NSMutableDictionary *p = [NSMutableDictionary dictionary];   // plist-safe values only
        NSString *audio = JFLang2(JFString(cfg[@"AudioLanguagePreference"]));
        NSString *subs = JFLang2(JFString(cfg[@"SubtitleLanguagePreference"])) ?: audio;
        if (audio.length) p[@"defaultAudioLanguage"] = audio;
        if (subs.length) p[@"defaultSubtitleLanguage"] = subs;
        NSString *mode = JFString(cfg[@"SubtitleMode"]) ?: @"";
        if ([mode isEqualToString:@"Always"]) p[@"autoSelectSubtitle"] = @2;
        else if ([mode isEqualToString:@"OnlyForced"]) { p[@"autoSelectSubtitle"] = @0; p[@"defaultSubtitleForced"] = @1; }
        else p[@"autoSelectSubtitle"] = @0;
        PXSettingSet(@"jf.accountProfile", p);
        PXLog(@"jellyfin: profile audio=%@ subtitles=%@ mode=%@", audio, subs, mode);
    }];
}

#pragma mark - Quick Connect (the "PIN" of the link screen)

- (void)createPin:(PXJSONBlock)done {
    if (![JFClient shared].configured) {
        if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:2 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Adresse du serveur absente") }]);
        return;
    }
    [[JFClient shared] quickConnectInitiate:^(id json, NSError *err) {
        NSDictionary *d = [json isKindOfClass:[NSDictionary class]] ? json : nil;
        NSString *secret = JFString(d[@"Secret"]), *code = JFString(d[@"Code"]);
        if (!secret.length || !code.length) {
            if (done) done(nil, err ?: [NSError errorWithDomain:@"Jellyfin" code:3 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Code indisponible") }]);
            return;
        }
        if (done) done(@{ @"id": secret, @"code": code }, err);
    }];
}

- (void)checkPin:(NSNumber *)pinId done:(PXJSONBlock)done {
    NSString *secret = [pinId isKindOfClass:[NSString class]] ? (NSString *)pinId : [pinId description];
    if (!secret.length) { if (done) done(nil, nil); return; }
    [[JFClient shared] quickConnectCheck:secret done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] || ![json[@"Authenticated"] boolValue]) {
            if (done) done(@{}, nil);
            return;
        }
        [[JFClient shared] authenticateWithQuickConnect:secret done:^(id result, NSError *authErr) {
            NSString *token = [result isKindOfClass:[NSDictionary class]] ? result[@"AccessToken"] : nil;
            if (token.length) {
                [self saveAuthToken:token];
                if (done) done(@{ @"authToken": token }, nil);
            } else if (done) done(nil, authErr ?: [NSError errorWithDomain:@"Jellyfin" code:401 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Connexion refusée") }]);
        }];
    }];
}

- (void)saveAuthToken:(NSString *)token {
    if (token.length) PXSettingSet(@"jf.token", token);
    [self refreshAccountProfile];
}

- (void)signOut {
    [[JFClient shared] signOut];
    PXSettingSet(@"jf.accountProfile", nil);
    PXSettingSet(@"jf.homeUser", nil);
    self.homeUserCache = nil;
    self.server = nil;
    PXLog(@"jellyfin: signed out");
    [[NSNotificationCenter defaultCenter] postNotificationName:PXHomeUserDidChange object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:PXSelectedServersDidChange object:self];
}

#pragma mark - Profile (single Jellyfin user)

- (NSArray *)homeUsers {
    if (_homeUserCache.count) return _homeUserCache;
    if (!self.isLinked) return @[];
    JFClient *c = [JFClient shared];
    NSDictionary *u = @{ @"uuid": c.userId ?: @"", @"title": c.userName ?: @"", @"username": c.userName ?: @"",
                         @"admin": @YES, @"guest": @NO, @"restricted": @NO, @"protected": @NO };
    _homeUserCache = @[ u ];
    PXSettingSet(@"jf.homeUser", u);
    return _homeUserCache;
}

- (NSDictionary *)currentHomeUser { return self.homeUsers.firstObject; }

- (void)fetchHomeUsers:(PXJSONBlock)done {
    if (!self.isLinked) { if (done) done(@[], nil); return; }
    [[JFClient shared] fetchCurrentUser:^(id json, NSError *err) {
        self.homeUserCache = nil;
        NSArray *users = self.homeUsers;
        if (done) done(users, err);
    }];
}

- (void)switchToHomeUser:(NSDictionary *)user pin:(NSString *)pin done:(PXJSONBlock)done {
    // One user per server: nothing to switch.
    if (done) done(user, nil);
}

#pragma mark - Servers

- (PXServer *)primaryServer {
    if (![JFClient shared].configured) return nil;
    if (!_server) _server = [[PXServer alloc] initWithResource:@{ @"clientIdentifier": [JFClient shared].serverId ?: @"jellyfin",
                                                                  @"name": self.serverName ?: @"Jellyfin" }];
    return _server;
}

- (void)setPrimaryServer:(PXServer *)server { _server = server; }

- (NSArray *)servers {
    PXServer *s = self.primaryServer;
    return s ? @[ s ] : @[];
}

- (PXServer *)serverWithID:(NSString *)identifier {
    // A single server: every item tag / Companion machine identifier leads here.
    return self.primaryServer;
}

- (PXServer *)serverFor:(NSDictionary *)metadata { return self.primaryServer; }

- (BOOL)hasServerSelection { return NO; }   // no multi-server choice to make

- (NSArray *)selectedServers {
    PXServer *s = self.primaryServer;
    return s ? @[ s ] : @[];
}

- (void)setSelectedServers:(NSArray *)servers {
    [[NSNotificationCenter defaultCenter] postNotificationName:PXSelectedServersDidChange object:self];
}

- (void)fetchServers:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    if (!c.configured) { if (done) done(@[], nil); return; }
    [c fetchPublicInfo:^(id json, NSError *err) {
        if (!self.primaryServer) { if (done) done(@[], err); return; }
        NSDictionary *resource = self.primaryServer.resource;
        if (done) done(@[ resource ], err);
    }];
}

- (void)connectToServer:(NSDictionary *)resource done:(PXJSONBlock)done {
    NSArray *connections = [resource[@"connections"] isKindOfClass:[NSArray class]] ? resource[@"connections"] : @[];
    NSString *uri = [connections.firstObject isKindOfClass:[NSDictionary class]] ? connections.firstObject[@"uri"] : nil;
    if ([uri isKindOfClass:[NSString class]] && uri.length) [[JFClient shared] setServerURL:uri];
    self.server = nil;
    PXServer *s = self.primaryServer;
    if (!s) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:2 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Adresse du serveur absente") }]); return; }
    [s connect:done];
}

- (void)reconnect:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    if (!c.configured) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:2 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Aucun serveur configuré") }]); return; }
    [c fetchPublicInfo:^(id json, NSError *err) {
        if (err && done) { done(nil, err); return; }
        [c ensureViews:^{
            if (done) done(@{ @"uri": c.serverURL ?: @"" }, nil);
        }];
    }];
}

#pragma mark - Discover (out of scope for v1)

- (PXServer *)onlineProvider { return nil; }

- (void)fetchWatchlist:(PXJSONBlock)done { if (done) done(@[], nil); }
- (BOOL)isWatchlisted:(NSString *)guid { return NO; }
- (void)setWatchlisted:(BOOL)on guid:(NSString *)guid done:(PXJSONBlock)done { if (done) done(@(on), nil); }

- (void)findLocalForGuid:(NSString *)guid done:(PXJSONBlock)done {
    // Items are local already: jf://<type>/<id> resolves to their metadata.
    NSString *itemId = [guid hasPrefix:@"jf://"] ? [guid componentsSeparatedByString:@"/"].lastObject : nil;
    if (!itemId.length || !self.primaryServer) { if (done) done(nil, nil); return; }
    [self.primaryServer metadata:itemId done:^(NSDictionary *m, NSError *err) {
        if (done) done(m ? [PXItem itemWithJSON:m] : nil, err);
    }];
}

- (void)searchOnline:(NSString *)query done:(PXJSONBlock)done { if (done) done(@[], nil); }

#pragma mark - Requests (always the one server)

- (void)get:(NSString *)path done:(PXJSONBlock)done {
    PXServer *s = self.primaryServer;
    if (!s) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:2 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Serveur non configuré") }]); return; }
    [s get:path done:done];
}

- (void)put:(NSString *)path { [self put:path done:nil]; }
- (void)put:(NSString *)path done:(PXJSONBlock)done { [self.primaryServer put:path done:done]; }
- (NSURL *)imageURL:(NSString *)thumb width:(int)w height:(int)h { return [self.primaryServer imageURL:thumb width:w height:h]; }
- (NSURL *)artURL:(NSString *)art width:(int)w height:(int)h blur:(int)blur { return [self.primaryServer artURL:art width:w height:h blur:blur]; }
- (void)metadata:(NSString *)ratingKey done:(PXJSONBlock)done { [self.primaryServer metadata:ratingKey done:done]; }

- (void)preparePlayback:(NSDictionary *)metadata offset:(double)seconds done:(PXJSONBlock)done {
    PXServer *s = self.primaryServer;
    if (!s) { if (done) done(nil, [NSError errorWithDomain:@"Jellyfin" code:2 userInfo:@{ NSLocalizedDescriptionKey: PXL(@"Serveur non configuré") }]); return; }
    [s preparePlayback:metadata offset:seconds done:done];
}

- (void)reportTimeline:(NSDictionary *)metadata state:(NSString *)state timeMs:(long long)t {
    [[self serverFor:metadata] reportTimeline:metadata state:state timeMs:t];
}

- (void)stopTranscode:(NSString *)session { [self.primaryServer stopTranscode:session]; }
- (void)setWatched:(BOOL)watched item:(NSDictionary *)metadata { [[self serverFor:metadata] setWatched:watched item:metadata]; }

- (void)selectStreamsForPart:(NSDictionary *)part audio:(NSInteger)audioID subtitle:(NSInteger)subtitleID done:(PXJSONBlock)done {
    [self.primaryServer selectStreamsForPart:part audio:audioID subtitle:subtitleID done:done];
}

@end
