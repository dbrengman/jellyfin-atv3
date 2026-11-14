#import "PXServer.h"
#import "PXSettings.h"
#import "PXLog.h"
#import "PXLocalize.h"
#import "PXItem.h"
#import "JFClient.h"
#import "JFModel.h"

// PXServer keeps its Plex-shaped API: the screens (and PXItem) still ask for
// /library/sections/… and get MediaContainer dictionaries. Every request is
// translated here to a Jellyfin endpoint and every BaseItemDto is mapped by
// JFModel. Playback URLs are built client-side; PlaybackInfo is not needed.

static NSError *jfError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"Jellyfin" code:code userInfo:@{ NSLocalizedDescriptionKey: message ?: @"Erreur Jellyfin" }];
}

static NSDictionary *parseQuery(NSString *qs) {
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    for (NSString *pair in [qs componentsSeparatedByString:@"&"]) {
        if (!pair.length) continue;
        NSRange eq = [pair rangeOfString:@"="];
        NSString *k = eq.location == NSNotFound ? pair : [pair substringToIndex:eq.location];
        NSString *v = eq.location == NSNotFound ? @"" : [pair substringFromIndex:NSMaxRange(eq)];
        v = [v stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        v = [v stringByRemovingPercentEncoding] ?: v;
        k = [k stringByRemovingPercentEncoding] ?: k;
        if (k.length) q[k] = v;
    }
    return q;
}

static NSArray *itemsOf(id json) {
    if ([json isKindOfClass:[NSDictionary class]]) {
        id items = json[@"Items"];
        return [items isKindOfClass:[NSArray class]] ? items : @[];
    }
    return [json isKindOfClass:[NSArray class]] ? json : @[];
}

static NSInteger totalOf(id json) {
    if ([json isKindOfClass:[NSDictionary class]] && json[@"TotalRecordCount"])
        return [json[@"TotalRecordCount"] integerValue];
    return (NSInteger)itemsOf(json).count;
}

static NSDictionary *hub(NSString *identifier, NSString *title, NSString *type, NSArray *items) {
    NSArray *list = items ?: @[];
    return @{ @"hubIdentifier": identifier ?: @"", @"title": title ?: @"", @"type": type ?: @"mixed",
              @"size": @(list.count), @"Metadata": list };
}

static NSDictionary *hubsContainer(NSArray *hubs) {
    NSArray *list = hubs ?: @[];
    return [@{ @"size": @(list.count), @"totalSize": @(list.count), @"offset": @0, @"Hub": list } mutableCopy];
}

static NSDictionary *emptyContainer(void) { return JFContainer(@[], 0, 0); }

// Tag every item / section dictionary of a response with its server.
static void tagServer(id obj, NSString *serverID) {
    if (![obj isKindOfClass:[NSMutableDictionary class]]) return;
    for (NSString *key in @[ @"Metadata", @"Directory", @"Hub" ]) {
        id list = obj[key];
        if (![list isKindOfClass:[NSArray class]]) continue;
        for (id d in list) {
            if (![d isKindOfClass:[NSMutableDictionary class]]) continue;
            d[@"_server"] = serverID;
            if ([key isEqual:@"Hub"]) tagServer(d, serverID);
        }
    }
}

static NSString *sectionPlexType(NSString *collectionType) {
    if ([collectionType isEqual:@"movies"]) return @"movie";
    if ([collectionType isEqual:@"tvshows"]) return @"show";
    if ([collectionType isEqual:@"boxsets"]) return @"collection";
    if ([collectionType isEqual:@"music"]) return @"artist";
    if ([collectionType isEqual:@"photos"]) return @"photo";
    if ([collectionType isEqual:@"homevideos"]) return @"movie";
    if ([collectionType isEqual:@"musicvideos"]) return @"movie";
    return nil;
}

static NSString *sectionItemTypes(NSString *collectionType) {
    if ([collectionType isEqual:@"movies"]) return @"Movie";
    if ([collectionType isEqual:@"tvshows"]) return @"Series";
    if ([collectionType isEqual:@"boxsets"]) return @"BoxSet";
    if ([collectionType isEqual:@"music"]) return @"MusicAlbum";
    if ([collectionType isEqual:@"photos"]) return @"PhotoAlbum";
    if ([collectionType isEqual:@"homevideos"]) return @"Video";
    if ([collectionType isEqual:@"musicvideos"]) return @"MusicVideo";
    return @"Movie,Series,Episode,BoxSet";
}

static NSString *typeItemTypes(NSString *plexType) {
    if ([plexType isEqual:@"8"]) return @"MusicArtist";
    if ([plexType isEqual:@"9"]) return @"MusicAlbum";
    if ([plexType isEqual:@"10"]) return @"Audio";
    if ([plexType isEqual:@"13"]) return @"PhotoAlbum";
    if ([plexType isEqual:@"14"]) return @"Photo";
    return nil;
}

static NSString *expandDecade(NSString *decade) {
    NSInteger d = [decade integerValue];
    if (d <= 0) return decade;
    d = (d / 10) * 10;
    NSMutableArray *years = [NSMutableArray array];
    for (NSInteger y = d; y < d + 10; y++) [years addObject:[@(y) stringValue]];
    return [years componentsJoinedByString:@","];
}

@implementation PXServer {
    NSDictionary *_resource;
    NSMutableDictionary *_sessions;     // itemId -> PlaySessionId
    NSMutableDictionary *_methods;      // itemId -> DirectPlay / Transcode
    NSMutableDictionary *_mediaSources; // itemId -> MediaSourceId
    NSMutableSet *_started;             // itemIds already reported to /Sessions/Playing
}

- (instancetype)initWithResource:(NSDictionary *)resource {
    if ((self = [super init])) {
        _resource = resource ?: @{};
        _sessions = [NSMutableDictionary dictionary];
        _methods = [NSMutableDictionary dictionary];
        _mediaSources = [NSMutableDictionary dictionary];
        _started = [NSMutableSet set];
    }
    return self;
}

- (instancetype)initOnlineProvider:(NSString *)baseURL identifier:(NSString *)identifier name:(NSString *)name {
    return [self initWithResource:@{ @"clientIdentifier": identifier ?: @"online", @"name": name ?: @"Jellyfin",
                                     @"owned": @NO, @"presence": @YES, @"connections": baseURL ? @[ @{ @"uri": baseURL } ] : @[] }];
}

- (void)updateResource:(NSDictionary *)resource { if (resource) _resource = resource; }

- (NSDictionary *)resource {
    NSMutableDictionary *r = [_resource mutableCopy] ?: [NSMutableDictionary dictionary];
    r[@"clientIdentifier"] = self.identifier;
    r[@"name"] = self.name;
    r[@"owned"] = @YES;
    r[@"presence"] = @YES;
    if (self.token.length) r[@"accessToken"] = self.token;
    if (self.uri.length) r[@"connections"] = @[ @{ @"uri": self.uri,
        @"protocol": [self.uri hasPrefix:@"https://"] ? @"https" : @"http" } ];
    return r;
}

- (NSString *)identifier {
    NSString *sid = [JFClient shared].serverId;
    if (sid.length) return sid;
    NSString *rid = _resource[@"clientIdentifier"];
    return [rid isKindOfClass:[NSString class]] && rid.length ? rid : @"jellyfin";
}

- (NSString *)name {
    NSString *n = _resource[@"name"];
    if ([n isKindOfClass:[NSString class]] && n.length) return n;
    return [JFClient shared].serverName ?: @"Jellyfin";
}

- (NSString *)sourceTitle {
    NSString *s = _resource[@"sourceTitle"];
    return [s isKindOfClass:[NSString class]] && s.length ? s : nil;
}

- (BOOL)owned { return YES; }
- (BOOL)online { return YES; }
- (BOOL)provider { return NO; }
- (NSString *)token { return [JFClient shared].token; }
- (NSString *)uri { return [JFClient shared].serverURL; }
- (BOOL)connected { return [JFClient shared].configured; }

- (NSString *)description {
    return [NSString stringWithFormat:@"<PXServer %@ %@>", self.name, self.uri ?: @"(not connected)"];
}

#pragma mark - Connection

- (void)connect:(PXJSONBlock)done {
    if (!self.connected) {
        if (done) done(nil, jfError(2, PXL(@"Adresse du serveur absente")));
        return;
    }
    [[JFClient shared] fetchPublicInfo:^(id json, NSError *err) {
        [[JFClient shared] ensureViews:^{
            if (done) done(@{ @"uri": self.uri ?: @"" }, err);
        }];
    }];
}

- (void)reconnect:(PXJSONBlock)done {
    [self connect:done];
}

#pragma mark - Plex-shaped GET

- (void)get:(NSString *)path done:(PXJSONBlock)done {
    if (!self.connected) {
        if (done) done(nil, jfError(2, PXL(@"Serveur non configuré")));
        return;
    }
    [self route:path done:^(id json, NSError *err) {
        if (json) tagServer(json, self.identifier);
        if (done) done(json, err);
    }];
}

- (void)route:(NSString *)path done:(PXJSONBlock)done {
    NSString *p = path;
    NSDictionary *q = @{};
    NSRange r = [path rangeOfString:@"?"];
    if (r.location != NSNotFound) {
        p = [path substringToIndex:r.location];
        q = parseQuery([path substringFromIndex:NSMaxRange(r)]);
    }

    if ([p isEqual:@"/library/sections"]) { [self sections:done]; return; }

    if ([p hasPrefix:@"/library/sections/"]) {
        NSString *rest = [p substringFromIndex:@"/library/sections/".length];
        NSArray *c = [rest componentsSeparatedByString:@"/"];
        NSString *sid = c.firstObject;
        if (c.count == 2 && [c[1] isEqual:@"all"]) { [self itemsForSection:sid query:q done:done]; return; }
        if (c.count == 2 && [c[1] isEqual:@"collections"]) { [self collectionsForSection:sid done:done]; return; }
        if (c.count == 2) { [self filtersForSection:sid kind:c[1] done:done]; return; }
        done(emptyContainer(), nil); return;
    }

    if ([p hasPrefix:@"/library/metadata/"]) {
        NSString *rest = [p substringFromIndex:@"/library/metadata/".length];
        NSArray *c = [rest componentsSeparatedByString:@"/"];
        NSString *itemId = c.firstObject;
        if (c.count == 1) { [self metadataForItem:itemId query:q done:done]; return; }
        NSString *what = c[1];
        if ([what isEqual:@"children"]) { [self childrenOfItem:itemId done:done]; return; }
        if ([what isEqual:@"allLeaves"]) { [self leavesOfItem:itemId done:done]; return; }
        if ([what isEqual:@"similar"]) { [self similarToItem:itemId done:done]; return; }
        if ([what isEqual:@"subtitles"] || [what isEqual:@"extras"]) { done(emptyContainer(), nil); return; }
        done(emptyContainer(), nil); return;
    }

    if ([p hasPrefix:@"/library/collections/"]) {
        NSString *rest = [p substringFromIndex:@"/library/collections/".length];
        NSString *cid = [[rest componentsSeparatedByString:@"/"] firstObject];
        [self collectionChildren:cid done:done];
        return;
    }

    if ([p isEqual:@"/playlists"]) { [self playlists:q done:done]; return; }
    if ([p hasPrefix:@"/playlists/"]) {
        NSString *rest = [p substringFromIndex:@"/playlists/".length];
        NSArray *c = [rest componentsSeparatedByString:@"/"];
        if (c.count >= 2 && [c[1] isEqual:@"items"]) { [self playlistItems:c.firstObject query:q done:done]; return; }
        done(emptyContainer(), nil); return;
    }

    if ([p isEqual:@"/hubs"]) {
        NSInteger n = [q[@"count"] integerValue];
        [self hubsWithCount:n > 0 ? n : 12 done:done];
        return;
    }
    if ([p isEqual:@"/hubs/promoted"]) {
        NSInteger n = [q[@"count"] integerValue];
        [self promotedHubs:q count:n > 0 ? n : 20 done:done];
        return;
    }
    if ([p isEqual:@"/hubs/search"]) { [self searchHubs:q done:done]; return; }
    if ([p hasPrefix:@"/hubs/sections"]) { done(hubsContainer(@[]), nil); return; }

    if ([p hasPrefix:@"/:/scrobble"] || [p hasPrefix:@"/:/unscrobble"]) {
        done(emptyContainer(), nil);
        return;
    }
    if ([p hasPrefix:@"/library/all"]) { done(emptyContainer(), nil); return; }

    PXLog(@"jellyfin: unsupported path %@", p);
    done(emptyContainer(), nil);
}

#pragma mark - Sections

- (void)sections:(PXJSONBlock)done {
    [[JFClient shared] ensureViews:^{
        NSMutableArray *dirs = [NSMutableArray array];
        for (NSDictionary *v in [[JFClient shared] cachedViews]) {
            if (![v isKindOfClass:[NSDictionary class]]) continue;
            NSString *ct = [v[@"CollectionType"] isKindOfClass:[NSString class]] ? v[@"CollectionType"] : nil;
            if (!ct.length) continue;
            NSString *type = sectionPlexType(ct);
            if (!type) continue;
            NSMutableDictionary *d = [NSMutableDictionary dictionary];
            d[@"key"] = [v[@"Id"] description] ?: @"";
            d[@"title"] = v[@"Name"] ?: @"";
            d[@"type"] = type;
            d[@"librarySectionID"] = d[@"key"];
            NSString *primary = JFPrimaryImage(v), *art = JFBackdropImage(v);
            if (primary) d[@"thumb"] = primary;
            if (art) d[@"art"] = art;
            [dirs addObject:d];
        }
        done(JFDirectoryContainer(dirs), nil);
    }];
}

- (void)itemsForSection:(NSString *)sid query:(NSDictionary *)q done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSString *collection = [c sectionTypeForId:sid];
    NSMutableDictionary *jq = [NSMutableDictionary dictionary];
    jq[@"UserId"] = c.userId ?: @"";
    jq[@"ParentId"] = sid ?: @"";
    jq[@"Recursive"] = @"true";
    jq[@"Fields"] = JFFields();
    jq[@"ImageTypeLimit"] = @"1";
    jq[@"EnableImageTypes"] = @"Primary,Backdrop,Thumb";
    NSString *include = typeItemTypes([q[@"type"] description]) ?: sectionItemTypes(collection);
    if (include.length) jq[@"IncludeItemTypes"] = include;

    NSString *sort = [q[@"sort"] description];
    if ([sort isEqual:@"titleSort"]) { jq[@"SortBy"] = @"SortName"; jq[@"SortOrder"] = @"Ascending"; }
    else if ([sort isEqual:@"addedAt:desc"]) { jq[@"SortBy"] = @"DateCreated"; jq[@"SortOrder"] = @"Descending"; }
    else if ([sort isEqual:@"audienceRating:desc"]) { jq[@"SortBy"] = @"CommunityRating"; jq[@"SortOrder"] = @"Descending"; }
    else if ([sort isEqual:@"originallyAvailableAt:desc"] || [sort isEqual:@"episode.originallyAvailableAt:desc"]) {
        jq[@"SortBy"] = @"PremiereDate"; jq[@"SortOrder"] = @"Descending";
    } else { jq[@"SortBy"] = @"SortName"; jq[@"SortOrder"] = @"Ascending"; }

    if ([q[@"unwatched"] boolValue]) jq[@"Filters"] = @"IsUnplayed";
    if (q[@"genre"]) jq[@"Genres"] = q[@"genre"];
    if (q[@"actor"]) jq[@"PersonIds"] = q[@"actor"];
    if (q[@"label"]) jq[@"Tags"] = q[@"label"];
    if (q[@"decade"]) jq[@"Years"] = expandDecade([q[@"decade"] description]);
    NSString *res = [q[@"resolution"] description];
    if ([res isEqual:@"4K"]) jq[@"MinHeight"] = @"1800";
    else if ([res isEqual:@"1080"]) { jq[@"MinHeight"] = @"1000"; jq[@"MaxHeight"] = @"1080"; }
    else if ([res isEqual:@"720"]) { jq[@"MinHeight"] = @"700"; jq[@"MaxHeight"] = @"720"; }
    else if ([res isEqual:@"480"]) jq[@"MaxHeight"] = @"480";

    NSInteger start = [q[@"X-Plex-Container-Start"] integerValue];
    NSInteger size = [q[@"X-Plex-Container-Size"] integerValue];
    if (start > 0) jq[@"StartIndex"] = @(start);
    if (size > 0) jq[@"Limit"] = @(size);

    [c get:@"/Items" query:jq done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        NSArray *items = JFItems(itemsOf(json));
        done(JFContainer(items, totalOf(json), start), err);
    }];
}

- (void)collectionsForSection:(NSString *)sid done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"ParentId": sid ?: @"", @"Recursive": @"true",
                          @"IncludeItemTypes": @"BoxSet", @"SortBy": @"SortName", @"SortOrder": @"Ascending",
                          @"Fields": JFFields(), @"ImageTypeLimit": @"1", @"EnableImageTypes": @"Primary,Backdrop,Thumb" };
    [c get:@"/Items" query:jq done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        done(JFContainer(JFItems(itemsOf(json)), totalOf(json), 0), err);
    }];
}

- (void)filtersForSection:(NSString *)sid kind:(NSString *)kind done:(PXJSONBlock)done {
    if ([kind isEqual:@"resolution"]) {
        NSArray *values = @[ @"4K", @"1080", @"720" ];
        NSMutableArray *dirs = [NSMutableArray array];
        for (NSString *v in values) [dirs addObject:@{ @"title": v, @"key": v }];
        done(JFDirectoryContainer(dirs), nil);
        return;
    }
    if ([kind isEqual:@"label"]) {
        // Jellyfin tags number in the thousands: not a usable TV list.
        done(JFDirectoryContainer(@[]), nil);
        return;
    }
    JFClient *c = [JFClient shared];
    NSString *collection = [c sectionTypeForId:sid];
    NSMutableDictionary *jq = [NSMutableDictionary dictionary];
    jq[@"UserId"] = c.userId ?: @"";
    jq[@"ParentId"] = sid ?: @"";
    NSString *include = sectionItemTypes(collection);
    if (include.length) jq[@"IncludeItemTypes"] = include;
    [c get:@"/Items/Filters2" query:jq done:^(id json, NSError *err) {
        NSMutableArray *dirs = [NSMutableArray array];
        if ([json isKindOfClass:[NSDictionary class]]) {
            if ([kind isEqual:@"genre"]) {
                for (id g in itemsOf(json[@"Genres"])) {
                    NSString *s = JFString(g);
                    if (s.length) [dirs addObject:@{ @"title": s, @"key": s }];
                }
            } else if ([kind isEqual:@"decade"]) {
                NSMutableArray *decades = [NSMutableArray array];
                for (id y in itemsOf(json[@"Years"])) {
                    NSInteger year = [y integerValue];
                    if (year <= 0) continue;
                    NSInteger decade = (year / 10) * 10;
                    NSNumber *n = @(decade);
                    if (![decades containsObject:n]) [decades addObject:n];
                }
                [decades sortUsingSelector:@selector(compare:)];
                for (NSNumber *d in decades)
                    [dirs addObject:@{ @"title": [d stringValue], @"key": [d stringValue] }];
            }
        }
        done(JFDirectoryContainer(dirs), err);
    }];
}

#pragma mark - Metadata

- (void)metadataForItem:(NSString *)itemId query:(NSDictionary *)q done:(PXJSONBlock)done {
    BOOL extras = q[@"includeExtras"] != nil;
    BOOL onDeck = q[@"includeOnDeck"] != nil;
    [self fetchMetadata:itemId extras:extras onDeck:onDeck done:done];
}

// Metadata of one item, already Plex-shaped (see fetchMetadata). Callers
// (detail, player, loading screens) use it directly with PXItemWithJSON.
- (void)metadata:(NSString *)ratingKey done:(PXJSONBlock)done {
    [self fetchMetadata:ratingKey extras:YES onDeck:NO done:done];
}

- (void)fetchMetadata:(NSString *)itemId extras:(BOOL)extras onDeck:(BOOL)onDeck done:(PXJSONBlock)done {
    if (!itemId.length) { done(nil, jfError(4, PXL(@"Élément introuvable"))); return; }
    JFClient *c = [JFClient shared];
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"Fields": JFDetailFields() };
    [c get:[NSString stringWithFormat:@"/Items/%@", itemId] query:jq done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]]) {
            done(nil, err ?: jfError(4, PXL(@"Élément introuvable")));
            return;
        }
        NSMutableDictionary *item = [JFItemDetail(json) mutableCopy];
        if (!item) { done(nil, jfError(4, PXL(@"Élément introuvable"))); return; }

        void (^finish)(void) = ^{ done(item, nil); };
        void (^withOnDeck)(void) = ^{
            BOOL series = [JFString(json[@"Type"]) isEqualToString:@"Series"];
            if (!onDeck || !series) { finish(); return; }
            NSDictionary *nq = @{ @"UserId": c.userId ?: @"", @"SeriesId": itemId, @"Limit": @"1", @"Fields": JFFields() };
            [c get:@"/Shows/NextUp" query:nq done:^(id next, NSError *e2) {
                NSArray *list = JFItems(itemsOf(next));
                if (list.count) item[@"OnDeck"] = @{ @"Metadata": list };
                finish();
            }];
        };
        void (^withExtras)(void) = ^{
            if (!extras) { withOnDeck(); return; }
            NSDictionary *eq = @{ @"UserId": c.userId ?: @"" };
            [c get:[NSString stringWithFormat:@"/Items/%@/SpecialFeatures", itemId] query:eq done:^(id ex, NSError *e3) {
                NSArray *list = JFItemsDetail(itemsOf(ex));
                if (list.count) item[@"Extras"] = @{ @"Metadata": list };
                withOnDeck();
            }];
        };
        [c get:[NSString stringWithFormat:@"/MediaSegments/%@", itemId] query:nil done:^(id seg, NSError *e4) {
            NSMutableArray *markers = [NSMutableArray array];
            for (NSDictionary *s in itemsOf(seg)) {
                if (![s isKindOfClass:[NSDictionary class]]) continue;
                NSString *t = JFString(s[@"Type"]);
                NSString *type = [t isEqualToString:@"Intro"] ? @"intro" : ([t isEqualToString:@"Outro"] ? @"credits" : nil);
                if (!type) continue;
                [markers addObject:@{ @"type": type,
                                      @"startTimeOffset": @(JFTicksToMs(s[@"StartTicks"])),
                                      @"endTimeOffset": @(JFTicksToMs(s[@"EndTicks"])) }];
            }
            if (markers.count) item[@"Marker"] = markers;
            withExtras();
        }];
    }];
}

- (void)childrenOfItem:(NSString *)itemId done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"Fields": @"Type,SeriesId,SeasonId,ChildCount" };
    [c get:[NSString stringWithFormat:@"/Items/%@", itemId] query:jq done:^(id json, NSError *err) {
        NSString *type = [json isKindOfClass:[NSDictionary class]] ? JFString(json[@"Type"]) : nil;
        NSString *seriesId = [json isKindOfClass:[NSDictionary class]] ? JFString(json[@"SeriesId"]) : nil;
        NSMutableDictionary *q = [NSMutableDictionary dictionary];
        q[@"UserId"] = c.userId ?: @"";
        q[@"Fields"] = JFFields();
        q[@"ImageTypeLimit"] = @"1";
        q[@"EnableImageTypes"] = @"Primary,Backdrop,Thumb";
        NSString *path = @"/Items";
        if ([type isEqualToString:@"Series"]) {
            path = [NSString stringWithFormat:@"/Shows/%@/Seasons", itemId];
        } else if ([type isEqualToString:@"Season"] && seriesId.length) {
            path = [NSString stringWithFormat:@"/Shows/%@/Episodes", seriesId];
            q[@"SeasonId"] = itemId;
            q[@"SortBy"] = @"ParentIndexNumber,IndexNumber";
        } else if ([type isEqualToString:@"BoxSet"]) {
            q[@"ParentId"] = itemId;
            q[@"Recursive"] = @"true";
            q[@"IncludeItemTypes"] = @"Movie,Series,Episode";
            q[@"SortBy"] = @"SortName";
        } else if ([type isEqualToString:@"MusicArtist"]) {
            q[@"ArtistIds"] = itemId;
            q[@"Recursive"] = @"true";
            q[@"IncludeItemTypes"] = @"MusicAlbum";
            q[@"SortBy"] = @"SortName";
        } else if ([type isEqualToString:@"MusicAlbum"] || [type isEqualToString:@"PhotoAlbum"]) {
            q[@"ParentId"] = itemId;
            q[@"SortBy"] = @"ParentIndexNumber,IndexNumber";
        } else {
            q[@"ParentId"] = itemId;
            q[@"Recursive"] = @"false";
            q[@"SortBy"] = @"SortName";
        }
        [c get:path query:q done:^(id list, NSError *e2) {
            if (![list isKindOfClass:[NSDictionary class]] && e2) { done(nil, e2); return; }
            NSArray *items = JFItems(itemsOf(list));
            done(JFContainer(items, totalOf(list), 0), e2);
        }];
    }];
}

- (void)leavesOfItem:(NSString *)itemId done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"Fields": @"Type,SeriesId" };
    [c get:[NSString stringWithFormat:@"/Items/%@", itemId] query:jq done:^(id json, NSError *err) {
        NSString *type = [json isKindOfClass:[NSDictionary class]] ? JFString(json[@"Type"]) : nil;
        NSString *seriesId = [json isKindOfClass:[NSDictionary class]] ? JFString(json[@"SeriesId"]) : itemId;
        NSMutableDictionary *q = [NSMutableDictionary dictionary];
        q[@"UserId"] = c.userId ?: @"";
        q[@"Fields"] = JFFields();
        q[@"SortBy"] = @"ParentIndexNumber,IndexNumber";
        NSString *path = @"/Items";
        if ([type isEqualToString:@"Series"] || [type isEqualToString:@"Season"]) {
            path = [NSString stringWithFormat:@"/Shows/%@/Episodes", ([type isEqualToString:@"Series"] ? itemId : seriesId)];
            if ([type isEqualToString:@"Season"]) q[@"SeasonId"] = itemId;
        } else {
            q[@"ParentId"] = itemId;
            q[@"Recursive"] = @"true";
            q[@"IncludeItemTypes"] = @"Episode";
        }
        [c get:path query:q done:^(id list, NSError *e2) {
            if (![list isKindOfClass:[NSDictionary class]] && e2) { done(nil, e2); return; }
            done(JFContainer(JFItems(itemsOf(list)), totalOf(list), 0), e2);
        }];
    }];
}

- (void)similarToItem:(NSString *)itemId done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *q = @{ @"UserId": c.userId ?: @"", @"Limit": @"20", @"Fields": JFFields() };
    [c get:[NSString stringWithFormat:@"/Items/%@/Similar", itemId] query:q done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        done(JFContainer(JFItems(itemsOf(json)), totalOf(json), 0), err);
    }];
}

- (void)collectionChildren:(NSString *)collectionId done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *q = @{ @"UserId": c.userId ?: @"", @"ParentId": collectionId ?: @"", @"Recursive": @"true",
                         @"IncludeItemTypes": @"Movie,Series,Episode", @"SortBy": @"SortName",
                         @"Fields": JFFields(), @"ImageTypeLimit": @"1", @"EnableImageTypes": @"Primary,Backdrop,Thumb" };
    [c get:@"/Items" query:q done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        done(JFContainer(JFItems(itemsOf(json)), totalOf(json), 0), err);
    }];
}

#pragma mark - Playlists

- (void)playlists:(NSDictionary *)q done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"Recursive": @"true", @"IncludeItemTypes": @"Playlist",
                          @"Fields": JFFields() };
    [c get:@"/Items" query:jq done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        NSArray *type = q[@"playlistType"];
        NSMutableArray *items = [NSMutableArray array];
        for (NSDictionary *dto in itemsOf(json)) {
            // MediaType tells a music playlist from a video one.
            if ([type isEqual:@"audio"] && ![JFString(dto[@"MediaType"]) isEqual:@"Audio"]) continue;
            if ([type isEqual:@"video"] && [JFString(dto[@"MediaType"]) isEqual:@"Audio"]) continue;
            NSDictionary *m = JFItem(dto);
            if (m) [items addObject:m];
        }
        done(JFContainer(items, (NSInteger)items.count, 0), err);
    }];
}

- (void)playlistItems:(NSString *)playlistId query:(NSDictionary *)q done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSMutableDictionary *jq = [NSMutableDictionary dictionary];
    jq[@"UserId"] = c.userId ?: @"";
    jq[@"Fields"] = JFFields();
    if (q[@"X-Plex-Container-Start"]) jq[@"StartIndex"] = q[@"X-Plex-Container-Start"];
    if (q[@"X-Plex-Container-Size"]) jq[@"Limit"] = q[@"X-Plex-Container-Size"];
    [c get:[NSString stringWithFormat:@"/Playlists/%@/Items", playlistId] query:jq done:^(id json, NSError *err) {
        if (![json isKindOfClass:[NSDictionary class]] && err) { done(nil, err); return; }
        done(JFContainer(JFItems(itemsOf(json)), totalOf(json), 0), err);
    }];
}

#pragma mark - Hubs

// One "latest" call per library of the home. itemTypes lets the shelves pick
// the right card shape.
- (void)fetchLatestForViews:(NSArray *)views limit:(NSInteger)limit done:(void (^)(NSArray *hubs))done {
    JFClient *c = [JFClient shared];
    dispatch_group_t group = dispatch_group_create();
    NSMutableDictionary *byId = [NSMutableDictionary dictionary];
    for (NSDictionary *v in views) {
        if (![v isKindOfClass:[NSDictionary class]]) continue;
        NSString *vid = [v[@"Id"] description];
        NSString *ct = v[@"CollectionType"];
        if (!vid.length || ![ct isKindOfClass:[NSString class]]) continue;
        dispatch_group_enter(group);
        NSDictionary *q = @{ @"UserId": c.userId ?: @"", @"ParentId": vid, @"Limit": @(limit), @"Fields": JFFields() };
        [c get:@"/Items/Latest" query:q done:^(id json, NSError *err) {
            NSArray *items = JFItems(itemsOf(json));
            if (items.count) {
                NSString *ident = nil, *title = nil, *type = nil;
                if ([ct isEqual:@"movies"]) { ident = @"home.movies.recent"; title = PXL(@"Films ajoutés récemment"); type = @"movie"; }
                else if ([ct isEqual:@"tvshows"]) { ident = @"home.television.recent"; title = PXL(@"Séries ajoutées récemment"); type = @"mixed"; }
                else if ([ct isEqual:@"boxsets"]) { ident = @"home.collections.recent"; title = PXL(@"Collections récentes"); type = @"movie"; }
                else if ([ct isEqual:@"music"]) { ident = @"home.music.recent"; title = PXL(@"Albums ajoutés récemment"); type = @"album"; }
                if (ident) byId[vid] = hub(ident, title, type, items);
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        NSMutableArray *out = [NSMutableArray array];
        for (NSDictionary *v in views) {
            NSString *vid = [v[@"Id"] description];
            if (vid && byId[vid]) [out addObject:byId[vid]];
        }
        done(out);
    });
}

- (void)hubsWithCount:(NSInteger)count done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSMutableArray *head = [NSMutableArray array];
    NSDictionary *rq = @{ @"UserId": c.userId ?: @"", @"Limit": @(count), @"MediaTypes": @"Video", @"Fields": JFFields() };
    [c get:@"/UserItems/Resume" query:rq done:^(id resume, NSError *e1) {
        NSArray *items = JFItems(itemsOf(resume));
        if (items.count) [head addObject:hub(@"home.continue", PXL(@"Continuer à regarder"), @"mixed", items)];
        NSDictionary *nq = @{ @"UserId": c.userId ?: @"", @"Limit": @(count), @"Fields": JFFields() };
        [c get:@"/Shows/NextUp" query:nq done:^(id next, NSError *e2) {
            NSArray *eps = JFItems(itemsOf(next));
            if (eps.count) [head addObject:hub(@"home.ondeck", PXL(@"À l'affiche"), @"episode", eps)];
            [[JFClient shared] ensureViews:^{
                [self fetchLatestForViews:[[JFClient shared] cachedViews] limit:count done:^(NSArray *latest) {
                    done(hubsContainer([head arrayByAddingObjectsFromArray:latest]), nil);
                }];
            }];
        }];
    }];
}

- (void)promotedHubs:(NSDictionary *)q count:(NSInteger)count done:(PXJSONBlock)done {
    NSMutableArray *views = [NSMutableArray array];
    NSString *ids = [q[@"contentDirectoryID"] isKindOfClass:[NSString class]] ? q[@"contentDirectoryID"] : nil;
    for (NSString *sid in [ids componentsSeparatedByString:@","]) {
        if (!sid.length) continue;
        NSString *ct = [[JFClient shared] sectionTypeForId:sid];
        if (ct.length) [views addObject:@{ @"Id": sid, @"CollectionType": ct }];
    }
    if (!views.count) views = [[[JFClient shared] cachedViews] mutableCopy] ?: [NSMutableArray array];
    JFClient *c = [JFClient shared];
    NSMutableArray *head = [NSMutableArray array];
    NSDictionary *rq = @{ @"UserId": c.userId ?: @"", @"Limit": @(count), @"MediaTypes": @"Video", @"Fields": JFFields() };
    [c get:@"/UserItems/Resume" query:rq done:^(id resume, NSError *e1) {
        NSArray *items = JFItems(itemsOf(resume));
        if (items.count) [head addObject:hub(@"home.continue", PXL(@"Continuer à regarder"), @"mixed", items)];
        NSDictionary *nq = @{ @"UserId": c.userId ?: @"", @"Limit": @(count), @"Fields": JFFields() };
        [c get:@"/Shows/NextUp" query:nq done:^(id next, NSError *e2) {
            NSArray *eps = JFItems(itemsOf(next));
            if (eps.count) [head addObject:hub(@"home.ondeck", PXL(@"À l'affiche"), @"episode", eps)];
            [self fetchLatestForViews:views limit:count done:^(NSArray *latest) {
                done(hubsContainer([head arrayByAddingObjectsFromArray:latest]), nil);
            }];
        }];
    }];
}

- (void)searchHubs:(NSDictionary *)q done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    NSString *term = [q[@"query"] isKindOfClass:[NSString class]] ? q[@"query"] : @"";
    NSInteger limit = [q[@"limit"] integerValue];
    if (limit <= 0) limit = 10;
    if (!term.length) { done(hubsContainer(@[]), nil); return; }
    NSDictionary *jq = @{ @"UserId": c.userId ?: @"", @"SearchTerm": term, @"Recursive": @"true",
                          @"IncludeItemTypes": @"Movie,Series,Season,Episode,BoxSet,MusicArtist,MusicAlbum,Audio,Photo",
                          @"Limit": @(limit * 4), @"Fields": JFFields() };
    [c get:@"/Items" query:jq done:^(id json, NSError *err) {
        NSMutableDictionary *groups = [NSMutableDictionary dictionary];
        for (NSDictionary *dto in itemsOf(json)) {
            NSDictionary *m = JFItem(dto);
            if (!m) continue;
            NSString *type = m[@"type"];
            // Collections have no search row: they join the movie shelf.
            if ([type isEqual:@"collection"]) type = @"movie";
            NSMutableArray *list = groups[type];
            if (!list) { list = [NSMutableArray array]; groups[type] = list; }
            if (list.count < (NSUInteger)limit) [list addObject:m];
        }
        NSArray *order = @[ @"movie", @"show", @"season", @"episode", @"artist", @"album", @"track", @"photo" ];
        NSDictionary *titles = @{ @"movie": PXL(@"Films"), @"show": PXL(@"Séries"), @"season": PXL(@"Saisons"),
                                  @"episode": PXL(@"Épisodes"), @"artist": PXL(@"Artistes"), @"album": PXL(@"Albums"),
                                  @"track": PXL(@"Morceaux"), @"photo": PXL(@"Photos") };
        NSMutableArray *hubs = [NSMutableArray array];
        for (NSString *type in order)
            if ([groups[type] count]) [hubs addObject:hub([@"search." stringByAppendingString:type], titles[type], type, groups[type])];
        done(hubsContainer(hubs), err);
    }];
}

#pragma mark - Images

- (NSURL *)imageURL:(NSString *)thumb width:(int)w height:(int)h {
    if (!thumb.length) return nil;
    return [[JFClient shared] imageURLForPath:thumb width:w height:h blur:0];
}

- (NSURL *)artURL:(NSString *)art width:(int)w height:(int)h blur:(int)blur {
    if (!art.length) return nil;
    return [[JFClient shared] imageURLForPath:art width:w height:h blur:blur];
}

#pragma mark - Playback

// What the A5 decodes in hardware with AVPlayer (Apple TV 3 specs):
// H.264 up to 1080p30 in MP4/MOV, AAC / MP3 audio.
static BOOL canDirectPlay(NSDictionary *media) {
    NSString *v = [media[@"videoCodec"] lowercaseString];
    NSString *a = [media[@"audioCodec"] lowercaseString];
    NSString *c = [media[@"container"] lowercaseString];
    NSString *fps = [media[@"videoFrameRate"] lowercaseString];
    BOOL okV = [v isEqualToString:@"h264"] && [media[@"height"] intValue] <= 1088 && [media[@"width"] intValue] <= 1920;
    BOOL okA = [@[ @"aac", @"mp3" ] containsObject:a ?: @""];
    BOOL okC = [@[ @"mp4", @"mov", @"m4v" ] containsObject:c ?: @""];
    BOOL okF = !([fps isEqualToString:@"60p"] || [fps isEqualToString:@"50p"]);
    return okV && okA && okC && okF;
}

- (NSString *)plexQuery {
    NSString *token = self.token ?: @"";
    return [NSString stringWithFormat:@"api_key=%@", PXEncode(token)];
}

- (void)preparePlayback:(NSDictionary *)metadata offset:(double)seconds done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    if (!c.configured) { done(nil, jfError(2, PXL(@"Serveur non configuré"))); return; }
    PXItem *it = [PXItem itemWithJSON:metadata];
    NSDictionary *media = it.media;
    NSDictionary *part = it.part;
    NSString *itemId = it.ratingKey;
    if (!itemId.length || !media || !part) { done(nil, jfError(3, PXL(@"Média indisponible"))); return; }

    NSString *mediaId = [media[@"id"] description] ?: itemId;
    NSInteger defaultAudio = [media[@"defaultAudioIndex"] integerValue];
    BOOL defaultTracks = !it.selectedSubtitle &&
        (!it.selectedAudio || it.selectedAudio.streamID == defaultAudio);
    BOOL direct = canDirectPlay(media) && defaultTracks && it.type != PXItemClip;

    _sessions[itemId] = NSUUID.UUID.UUIDString.lowercaseString;
    _mediaSources[itemId] = mediaId;
    _methods[itemId] = direct ? @"DirectPlay" : @"Transcode";
    [_started removeObject:itemId];

    if (direct) {
        NSDictionary *q = @{ @"Static": @"true", @"MediaSourceId": mediaId, @"api_key": c.token ?: @"" };
        NSString *url = [c absoluteURL:[NSString stringWithFormat:@"/Videos/%@/stream", itemId] query:q];
        done(@{ @"url": [NSURL URLWithString:url], @"directPlay": @YES, @"mode": PXL(@"Lecture directe") }, nil);
        return;
    }

    NSString *session = _sessions[itemId];
    NSInteger bitrate = [PXSettingGet(@"maxBitrate") integerValue] ?: 8000;
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[@"MediaSourceId"] = mediaId;
    q[@"VideoCodec"] = @"h264";
    q[@"AudioCodec"] = @"aac";
    q[@"AudioBitrate"] = @"192000";
    q[@"AudioChannels"] = @"2";
    q[@"VideoBitrate"] = @(MAX(1, bitrate) * 1000);
    q[@"MaxWidth"] = @"1920";
    q[@"MaxHeight"] = @"1080";
    q[@"StartTimeTicks"] = @"0";
    q[@"PlaySessionId"] = session;
    // Force a real H.264/AAC transcode: iOS 8 AVPlayer stalls on some copied
    // streams (AC-3 in particular) even when the source looks compatible.
    q[@"AllowVideoStreamCopy"] = @"false";
    q[@"AllowAudioStreamCopy"] = @"false";
    q[@"EnableAutoStreamCopy"] = @"false";
    if (it.selectedAudio) q[@"AudioStreamIndex"] = @(it.selectedAudio.streamID);
    if (it.selectedSubtitle) {
        q[@"SubtitleStreamIndex"] = @(it.selectedSubtitle.streamID);
        q[@"SubtitleMethod"] = @"Encode";
    }
    q[@"api_key"] = c.token ?: @"";
    NSString *url = [c absoluteURL:[NSString stringWithFormat:@"/Videos/%@/master.m3u8", itemId] query:q];
    PXLog(@"playback: transcode %@ (%@) session %@", itemId, media[@"container"], session);
    done(@{ @"url": [NSURL URLWithString:url], @"directPlay": @NO, @"session": session,
            @"mode": PXL(@"Transcodage H.264 · AAC") }, nil);
}

- (void)reportTimeline:(NSDictionary *)metadata state:(NSString *)state timeMs:(long long)t {
    NSString *itemId = metadata[@"ratingKey"];
    if (!itemId.length) return;
    JFClient *c = [JFClient shared];
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"ItemId"] = itemId;
    if (_sessions[itemId]) body[@"PlaySessionId"] = _sessions[itemId];
    if (_mediaSources[itemId]) body[@"MediaSourceId"] = _mediaSources[itemId];
    body[@"PositionTicks"] = @(MAX(0, t) * 10000);
    body[@"IsPaused"] = @([state isEqual:@"paused"]);
    body[@"IsMuted"] = @NO;
    body[@"CanSeek"] = @YES;
    body[@"PlayMethod"] = _methods[itemId] ?: @"Transcode";
    body[@"RepeatMode"] = @"RepeatNone";
    if ([state isEqual:@"stopped"]) {
        [c post:@"/Sessions/Playing/Stopped" query:nil body:body done:nil];
        [_sessions removeObjectForKey:itemId];
        [_methods removeObjectForKey:itemId];
        [_mediaSources removeObjectForKey:itemId];
        [_started removeObject:itemId];
        return;
    }
    if ([state isEqual:@"playing"] && ![_started containsObject:itemId]) {
        [_started addObject:itemId];
        [c post:@"/Sessions/Playing" query:nil body:body done:nil];
    } else {
        [c post:@"/Sessions/Playing/Progress" query:nil body:body done:nil];
    }
}

- (void)stopTranscode:(NSString *)session {
    if (!session.length) return;
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[@"deviceId"] = [JFClient shared].deviceId ?: @"";
    q[@"playSessionId"] = session;
    [[JFClient shared] delete:@"/Videos/ActiveEncodings" query:q done:nil];
}

- (void)setWatched:(BOOL)watched item:(NSDictionary *)metadata {
    NSString *itemId = metadata[@"ratingKey"];
    if (!itemId.length) return;
    NSDictionary *q = @{ @"UserId": [JFClient shared].userId ?: @"" };
    NSString *path = [NSString stringWithFormat:@"/UserPlayedItems/%@", itemId];
    if (watched) [[JFClient shared] post:path query:q body:nil done:nil];
    else [[JFClient shared] delete:path query:q done:nil];
}

- (void)selectStreamsForPart:(NSDictionary *)part audio:(NSInteger)audioID subtitle:(NSInteger)subtitleID done:(PXJSONBlock)done {
    NSString *itemId = [part[@"itemId"] description] ?: [part[@"id"] description];
    // audio: -1 unchanged, >= 0 stream index.
    // subtitles: -2 unchanged, -1 none, >= 0 stream index.
    NSInteger sub = -2;
    if (subtitleID == -1) sub = -1;
    else if (subtitleID >= 0) sub = subtitleID;
    JFSetTrackChoice(itemId, audioID >= 0 ? audioID : -1, sub);
    if (done) done(@{}, nil);
}

#pragma mark - Rating / tracks (PUT)

- (void)put:(NSString *)path done:(PXJSONBlock)done {
    NSString *p = path;
    NSDictionary *q = @{};
    NSRange r = [path rangeOfString:@"?"];
    if (r.location != NSNotFound) {
        p = [path substringToIndex:r.location];
        q = parseQuery([path substringFromIndex:NSMaxRange(r)]);
    }
    if ([p isEqual:@"/:/rate"]) {
        NSString *itemId = [q[@"key"] description];
        NSInteger rating = [q[@"rating"] integerValue];
        if (!itemId.length) { if (done) done(@{}, nil); return; }
        JFSetUserRating(itemId, rating > 0 ? rating : 0);
        NSDictionary *jq = @{ @"likes": rating > 0 ? @"true" : @"false" };
        NSString *api = [NSString stringWithFormat:@"/UserItems/%@/Rating", itemId];
        if (rating > 0) [[JFClient shared] post:api query:jq body:nil done:^(id j, NSError *e) { if (done) done(@{}, e); }];
        else [[JFClient shared] delete:api query:nil done:^(id j, NSError *e) { if (done) done(@{}, e); }];
        return;
    }
    if ([p hasPrefix:@"/library/parts/"]) {
        // Selections are already stored by -selectStreamsForPart:.
        if (done) done(@{}, nil);
        return;
    }
    PXLog(@"jellyfin: unsupported PUT %@", p);
    if (done) done(@{}, nil);
}

#pragma mark - Music

- (void)prepareAudio:(NSDictionary *)track done:(PXJSONBlock)done { [self prepareAudio:track convert:NO done:done]; }

- (void)prepareAudio:(NSDictionary *)track convert:(BOOL)convert done:(PXJSONBlock)done {
    JFClient *c = [JFClient shared];
    if (!c.configured) { done(nil, jfError(2, PXL(@"Serveur non configuré"))); return; }
    PXItem *it = [PXItem itemWithJSON:track];
    NSString *itemId = it.ratingKey;
    if (!itemId.length) { done(nil, jfError(3, PXL(@"Média indisponible"))); return; }
    NSString *codec = [it.media[@"audioCodec"] lowercaseString] ?: @"";
    NSString *mediaId = [it.media[@"id"] description] ?: itemId;
    _sessions[itemId] = NSUUID.UUID.UUIDString.lowercaseString;
    _mediaSources[itemId] = mediaId;
    _methods[itemId] = @"Transcode";
    if (!convert && [@[ @"mp3", @"aac", @"alac" ] containsObject:codec]) {
        NSDictionary *q = @{ @"Static": @"true", @"MediaSourceId": mediaId, @"api_key": c.token ?: @"" };
        NSString *url = [c absoluteURL:[NSString stringWithFormat:@"/Audio/%@/stream", itemId] query:q];
        _methods[itemId] = @"DirectPlay";
        done(@{ @"url": [NSURL URLWithString:url], @"directPlay": @YES }, nil);
        return;
    }
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[@"MediaSourceId"] = mediaId;
    q[@"AudioCodec"] = @"aac";
    q[@"AudioBitrate"] = @"320000";
    q[@"MaxAudioChannels"] = @"2";
    q[@"PlaySessionId"] = _sessions[itemId];
    q[@"EnableAutoStreamCopy"] = @"false";
    q[@"api_key"] = c.token ?: @"";
    NSString *url = [c absoluteURL:[NSString stringWithFormat:@"/Audio/%@/master.m3u8", itemId] query:q];
    done(@{ @"url": [NSURL URLWithString:url], @"directPlay": @NO, @"session": _sessions[itemId] }, nil);
}

- (void)stopAudioTranscode:(NSString *)session { [self stopTranscode:session]; }

#pragma mark - Text

- (void)getText:(NSString *)path done:(void (^)(NSString *))done {
    NSString *url = [[JFClient shared] absoluteURL:path query:@{ @"api_key": [JFClient shared].token ?: @"" }];
    [[[NSURLSession sharedSession] dataTaskWithURL:[NSURL URLWithString:url] completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSInteger code = [(NSHTTPURLResponse *)r statusCode];
        NSString *t = (!e && code == 200 && d.length) ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(t); });
    }] resume];
}

@end

NSString *PXServerTwinLabel(NSDictionary *resource, NSArray *resources) {
    NSString *name = resource[@"name"];
    NSUInteger same = 0;
    for (NSDictionary *r in resources) if ([r[@"name"] isEqual:name]) same++;
    if (same < 2) return nil;
    NSString *device = resource[@"device"], *platform = resource[@"platform"];
    if ([platform isKindOfClass:[NSString class]] && platform.length) return platform;
    if ([device isKindOfClass:[NSString class]] && device.length) return device;
    NSString *cid = resource[@"clientIdentifier"];
    return [cid isKindOfClass:[NSString class]] && cid.length >= 6 ? [cid substringToIndex:6] : nil;
}
