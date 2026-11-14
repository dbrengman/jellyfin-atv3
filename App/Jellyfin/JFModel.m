#import "JFModel.h"
#import "PXSettings.h"

NSString *JFFields(void) {
    return @"Overview,Genres,CommunityRating,CriticRating,OfficialRating,RunTimeTicks,UserData,"
           @"ImageTags,BackdropImageTags,ParentId,SeriesId,SeasonId,SeriesName,SeasonName,"
           @"IndexNumber,ParentIndexNumber,PremiereDate,ProductionYear,SortName,Studios,Taglines,"
           @"ChildCount,RecursiveItemCount,ProviderIds";
}

NSString *JFDetailFields(void) {
    return [JFFields() stringByAppendingString:@",People,MediaSources,MediaStreams,Chapters,RemoteTrailers"];
}

#pragma mark - Helpers

NSString *JFString(id v) {
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return nil;
}

double JFNum(id v) {
    return [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : 0;
}

NSInteger JFInteger(id v) {
    return [v respondsToSelector:@selector(integerValue)] ? [v integerValue] : 0;
}

double JFTicksToMs(id ticks) { return JFNum(ticks) / 10000.0; }

static NSArray *A(id v) { return [v isKindOfClass:[NSArray class]] ? v : @[]; }
static NSDictionary *D(id v) { return [v isKindOfClass:[NSDictionary class]] ? v : nil; }

static NSDictionary *firstStream(NSArray *streams, NSString *type) {
    for (NSDictionary *s in streams)
        if ([D(s) isKindOfClass:[NSDictionary class]] && [JFString(s[@"Type"]) isEqualToString:type]) return s;
    return nil;
}

NSString *JFLang2(NSString *code) {
    if (![code isKindOfClass:[NSString class]] || !code.length) return nil;
    NSString *l = [code lowercaseString];
    if (l.length <= 2) return [l isEqualToString:@"und"] ? nil : l;
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{ @"fre": @"fr", @"fra": @"fr", @"eng": @"en", @"spa": @"es", @"ger": @"de", @"deu": @"de",
                 @"ita": @"it", @"jpn": @"ja", @"por": @"pt", @"rus": @"ru", @"chi": @"zh", @"zho": @"zh",
                 @"kor": @"ko", @"dut": @"nl", @"nld": @"nl", @"swe": @"sv", @"nor": @"no", @"nob": @"no",
                 @"dan": @"da", @"fin": @"fi", @"pol": @"pl", @"tur": @"tr", @"gre": @"el", @"ell": @"el",
                 @"heb": @"he", @"hin": @"hi", @"ara": @"ar", @"cze": @"cs", @"ces": @"cs", @"hun": @"hu",
                 @"rum": @"ro", @"ron": @"ro", @"ukr": @"uk", @"tha": @"th", @"vie": @"vi", @"ind": @"id",
                 @"may": @"ms", @"msa": @"ms", @"per": @"fa", @"fas": @"fa", @"und": @"" };
    });
    NSString *r = map[l];
    return r.length ? r : l;
}

#pragma mark - Images

static NSString *imagePath(NSString *itemId, NSString *kind, NSString *tag) {
    if (!itemId.length || !kind.length) return nil;
    NSString *path = [NSString stringWithFormat:@"/Items/%@/Images/%@", itemId, kind];
    if ([tag isKindOfClass:[NSString class]] && tag.length)
        path = [path stringByAppendingFormat:@"?tag=%@", tag];
    return path;
}

NSString *JFPrimaryImage(NSDictionary *dto) {
    if (![dto isKindOfClass:[NSDictionary class]]) return nil;
    NSString *tag = [D(dto[@"ImageTags"])[@"Primary"] isKindOfClass:[NSString class]] ? dto[@"ImageTags"][@"Primary"] : nil;
    if (!tag.length) return nil;
    return imagePath(JFString(dto[@"Id"]), @"Primary", tag);
}

static NSString *jfBackdropPath(NSString *itemId, NSArray *tags) {
    if (![tags isKindOfClass:[NSArray class]]) return nil;
    NSString *tag = tags.count && [tags[0] isKindOfClass:[NSString class]] ? tags[0] : nil;
    if (!itemId.length || !tag.length) return nil;
    return imagePath(itemId, @"Backdrop/0", tag);
}

NSString *JFBackdropImage(NSDictionary *dto) {
    if (![dto isKindOfClass:[NSDictionary class]]) return nil;
    NSString *own = jfBackdropPath(JFString(dto[@"Id"]), dto[@"BackdropImageTags"]);
    if (own) return own;
    NSString *parent = JFString(dto[@"ParentBackdropItemId"]);
    NSArray *tags = dto[@"ParentBackdropImageTags"];
    return jfBackdropPath(parent, tags);
}

NSString *JFSeriesPoster(NSDictionary *dto) {
    if (![dto isKindOfClass:[NSDictionary class]]) return nil;
    NSString *seriesId = JFString(dto[@"SeriesId"]);
    NSString *tag = JFString(dto[@"SeriesPrimaryImageTag"]);
    if (!seriesId.length || !tag.length) return nil;
    return imagePath(seriesId, @"Primary", tag);
}

#pragma mark - Track choices

NSDictionary *JFTrackChoice(NSString *itemId) {
    if (!itemId.length) return nil;
    NSDictionary *all = PXSettingGet(@"jfTracks");
    NSDictionary *c = [all isKindOfClass:[NSDictionary class]] ? all[itemId] : nil;
    return [c isKindOfClass:[NSDictionary class]] ? c : nil;
}

NSNumber *JFUserRating(NSString *itemId) {
    if (!itemId.length) return nil;
    NSDictionary *all = PXSettingGet(@"jfRatings");
    id r = [all isKindOfClass:[NSDictionary class]] ? all[itemId] : nil;
    return [r isKindOfClass:[NSNumber class]] ? r : nil;
}

void JFSetUserRating(NSString *itemId, NSInteger rating) {
    if (!itemId.length) return;
    NSMutableDictionary *all = [PXSettingGet(@"jfRatings") mutableCopy] ?: [NSMutableDictionary dictionary];
    if (rating > 0) all[itemId] = @(rating);
    else [all removeObjectForKey:itemId];
    while (all.count > 500) [all removeObjectForKey:all.allKeys.firstObject];
    PXSettingSet(@"jfRatings", all);
}

void JFSetTrackChoice(NSString *itemId, NSInteger audio, NSInteger subtitle) {
    if (!itemId.length) return;
    NSMutableDictionary *all = [PXSettingGet(@"jfTracks") mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *c = [all[itemId] isKindOfClass:[NSDictionary class]] ? [all[itemId] mutableCopy] : [NSMutableDictionary dictionary];
    if (audio >= 0) c[@"audio"] = @(audio);
    if (subtitle >= -1) c[@"subtitle"] = @(subtitle);
    if (!c.count) return;
    all[itemId] = c;
    // The store only remembers recent titles.
    while (all.count > 500) [all removeObjectForKey:all.allKeys.firstObject];
    PXSettingSet(@"jfTracks", all);
}

#pragma mark - Types

NSString *JFTypeForDTO(NSDictionary *dto) {
    NSString *t = JFString(dto[@"Type"]);
    if ([t isEqualToString:@"Movie"]) return @"movie";
    if ([t isEqualToString:@"Series"]) return @"show";
    if ([t isEqualToString:@"Season"]) return @"season";
    if ([t isEqualToString:@"Episode"]) return @"episode";
    if ([t isEqualToString:@"BoxSet"]) return @"collection";
    if ([t isEqualToString:@"Playlist"]) return @"playlist";
    if ([t isEqualToString:@"MusicArtist"]) return @"artist";
    if ([t isEqualToString:@"MusicAlbum"]) return @"album";
    if ([t isEqualToString:@"Audio"]) return @"track";
    if ([t isEqualToString:@"MusicVideo"] || [t isEqualToString:@"Video"] || [t isEqualToString:@"Trailer"] || [t isEqualToString:@"Clip"]) return @"clip";
    if ([t isEqualToString:@"PhotoAlbum"]) return @"photoalbum";
    if ([t isEqualToString:@"Photo"]) return @"photo";
    return @"clip";
}

#pragma mark - Streams / media

static NSInteger defaultAudioIndex(NSArray *streams, NSDictionary *source) {
    id d = source[@"DefaultAudioStreamIndex"];
    if (d && ![d isKindOfClass:[NSNull class]]) return JFInteger(d);
    NSDictionary *s = firstStream(streams, @"Audio");
    return s ? JFInteger(s[@"Index"]) : -1;
}

static NSArray *mapStreams(NSDictionary *dto, NSDictionary *source, NSString *itemId) {
    NSArray *streams = A(source[@"MediaStreams"]);
    if (!streams.count) streams = A(dto[@"MediaStreams"]);
    NSMutableArray *out = [NSMutableArray array];
    NSDictionary *choice = JFTrackChoice(itemId);
    NSInteger defaultAudio = defaultAudioIndex(streams, source);
    NSInteger audio = choice[@"audio"] ? JFInteger(choice[@"audio"]) : defaultAudio;
    NSInteger subtitle = choice[@"subtitle"] ? JFInteger(choice[@"subtitle"]) : -1;
    for (NSDictionary *s in streams) {
        if (![s isKindOfClass:[NSDictionary class]]) continue;
        NSString *kind = JFString(s[@"Type"]);
        NSInteger streamType = [kind isEqualToString:@"Video"] ? 1 : ([kind isEqualToString:@"Audio"] ? 2 : ([kind isEqualToString:@"Subtitle"] ? 3 : 0));
        if (!streamType) continue;
        NSInteger idx = JFInteger(s[@"Index"]);
        NSString *lang2 = JFLang2(JFString(s[@"Language"]));
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        m[@"id"] = @(idx);
        m[@"streamType"] = @(streamType);
        if (JFString(s[@"Codec"])) m[@"codec"] = JFString(s[@"Codec"]);
        if (lang2) m[@"languageTag"] = lang2;
        if (JFString(s[@"Language"])) m[@"languageCode"] = JFString(s[@"Language"]);
        if (lang2) m[@"language"] = lang2;
        NSString *title = JFString(s[@"DisplayTitle"]) ?: JFString(s[@"Title"]);
        if (title.length) { m[@"displayTitle"] = title; m[@"extendedDisplayTitle"] = title; }
        if (JFString(s[@"Profile"])) m[@"profile"] = JFString(s[@"Profile"]);
        if (s[@"Channels"]) m[@"channels"] = @(JFInteger(s[@"Channels"]));
        if (s[@"Width"]) m[@"width"] = @(JFInteger(s[@"Width"]));
        if (s[@"Height"]) m[@"height"] = @(JFInteger(s[@"Height"]));
        if (s[@"BitRate"]) m[@"bitRate"] = @(JFInteger(s[@"BitRate"]) / 1000);
        m[@"default"] = @([s[@"IsDefault"] boolValue]);
        m[@"forced"] = @([s[@"IsForced"] boolValue]);
        if (streamType == 2) m[@"selected"] = @(idx == audio);
        else if (streamType == 3) m[@"selected"] = @(subtitle >= 0 && idx == subtitle);
        [out addObject:m];
    }
    return out;
}

static NSString *resolutionName(double w, double h) {
    if (h >= 1800 || w >= 2500) return @"4k";
    if (h >= 1000 || w >= 1900) return @"1080";
    if (h >= 700) return @"720";
    return @"sd";
}

static NSString *frameRateName(id real, id average) {
    double fps = JFNum(real) ?: JFNum(average);
    if (fps <= 0) return nil;
    if (fps >= 45) return @"60p";
    if (fps >= 40) return @"50p";
    return fps > 26 ? @"30p" : @"24p";
}

static NSString *normalisedContainer(NSString *c) {
    NSString *l = [c lowercaseString];
    if (!l.length) return nil;
    if ([l containsString:@"mp4"] || [l containsString:@"m4v"]) return @"mp4";
    if ([l containsString:@"mov"]) return @"mov";
    if ([l containsString:@"mkv"]) return @"mkv";
    if ([l containsString:@"webm"]) return @"webm";
    if ([l containsString:@"avi"]) return @"avi";
    if ([l containsString:@"mpegts"]) return @"ts";
    return l;
}

static NSArray *mapMedia(NSDictionary *dto, NSString *itemId) {
    NSArray *sources = A(dto[@"MediaSources"]);
    if (!sources.count && A(dto[@"MediaStreams"]).count)
        sources = @[ @{ @"Id": itemId ?: @"", @"Container": JFString(dto[@"Container"]) ?: @"",
                        @"MediaStreams": dto[@"MediaStreams"], @"RunTimeTicks": dto[@"RunTimeTicks"] ?: @0 } ];
    if (!sources.count) return nil;
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *source in sources) {
        if (![source isKindOfClass:[NSDictionary class]]) continue;
        NSArray *streams = A(source[@"MediaStreams"]);
        if (!streams.count) streams = A(dto[@"MediaStreams"]);
        NSDictionary *video = firstStream(streams, @"Video");
        NSInteger audioIndex = defaultAudioIndex(streams, source);
        NSDictionary *audio = nil;
        for (NSDictionary *s in streams)
            if ([JFString(s[@"Type"]) isEqualToString:@"Audio"] && JFInteger(s[@"Index"]) == audioIndex) { audio = s; break; }
        if (!audio) audio = firstStream(streams, @"Audio");

        NSString *container = normalisedContainer(JFString(source[@"Container"]) ?: JFString(dto[@"Container"]));
        double duration = JFTicksToMs(source[@"RunTimeTicks"] ?: dto[@"RunTimeTicks"]);
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        NSString *mediaId = JFString(source[@"Id"]) ?: itemId;
        if (mediaId) m[@"id"] = mediaId;
        if (container) m[@"container"] = container;
        if (duration > 0) m[@"duration"] = @(duration);
        if (source[@"Bitrate"]) m[@"bitrate"] = @(JFInteger(source[@"Bitrate"]) / 1000);
        if (JFString(video[@"Codec"])) m[@"videoCodec"] = JFString(video[@"Codec"]);
        if (JFString(audio[@"Codec"])) m[@"audioCodec"] = JFString(audio[@"Codec"]);
        if (audio[@"Channels"]) m[@"audioChannels"] = @(JFInteger(audio[@"Channels"]));
        double w = JFNum(video[@"Width"]), h = JFNum(video[@"Height"]);
        if (w > 0) m[@"width"] = @(w);
        if (h > 0) m[@"height"] = @(h);
        if (h > 0 || w > 0) m[@"videoResolution"] = resolutionName(w, h);
        NSString *fps = frameRateName(video[@"RealFrameRate"], video[@"AverageFrameRate"]);
        if (fps) m[@"videoFrameRate"] = fps;
        m[@"defaultAudioIndex"] = @(audioIndex);

        NSArray *mapped = mapStreams(dto, source, itemId);
        NSMutableDictionary *part = [NSMutableDictionary dictionary];
        if (mediaId) part[@"id"] = mediaId;
        if (itemId) part[@"itemId"] = itemId;
        if (container) part[@"container"] = container;
        if (duration > 0) part[@"duration"] = @(duration);
        if (source[@"Size"]) part[@"size"] = source[@"Size"];
        part[@"Stream"] = mapped;
        m[@"Part"] = @[ part ];
        [out addObject:m];
    }
    return out;
}

static NSArray *mapChapters(NSDictionary *dto, NSDictionary *source) {
    NSArray *chapters = A(dto[@"Chapters"]);
    if (!chapters.count) chapters = A(source[@"Chapters"]);
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *c in chapters) {
        if (![c isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *m = [NSMutableDictionary dictionary];
        NSString *t = JFString(c[@"Name"]) ?: JFString(c[@"Title"]);
        if (t.length) m[@"tag"] = t;
        m[@"startTimeOffset"] = @(JFTicksToMs(c[@"StartPositionTicks"]));
        [out addObject:m];
    }
    return out;
}

#pragma mark - Item

static NSMutableArray *tagDicts(NSArray *values) {
    NSMutableArray *out = [NSMutableArray array];
    for (id v in values) {
        NSString *s = JFString(v);
        if (s.length) [out addObject:@{ @"tag": s }];
    }
    return out;
}

static NSArray *peopleOfType(NSDictionary *dto, NSString *type) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *p in A(dto[@"People"])) {
        if (![p isKindOfClass:[NSDictionary class]]) continue;
        NSString *t = JFString(p[@"Type"]);
        if (type && ![t isEqualToString:type]) continue;
        if (type && [type isEqualToString:@"Actor"] && [t isEqualToString:@"GuestStar"]) { /* included below */ }
        [out addObject:p];
    }
    return out;
}

static NSDictionary *mapItem(NSDictionary *dto, BOOL detail) {
    if (![dto isKindOfClass:[NSDictionary class]]) return nil;
    NSString *jfId = JFString(dto[@"Id"]);
    if (!jfId.length) return nil;
    NSString *type = JFTypeForDTO(dto);
    NSMutableDictionary *m = [NSMutableDictionary dictionary];

    m[@"ratingKey"] = jfId;
    m[@"type"] = type;
    m[@"title"] = JFString(dto[@"Name"]) ?: @"";
    NSString *overview = JFString(dto[@"Overview"]);
    if (overview.length) m[@"summary"] = overview;
    NSNumber *year = [dto[@"ProductionYear"] isKindOfClass:[NSNumber class]] ? dto[@"ProductionYear"] : nil;
    if (!year && [dto[@"PremiereDate"] isKindOfClass:[NSString class]]) {
        NSString *p = dto[@"PremiereDate"];
        if (p.length >= 4) year = @([[p substringToIndex:4] integerValue]);
    }
    if (year) m[@"year"] = year;
    if (JFString(dto[@"OfficialRating"])) m[@"contentRating"] = JFString(dto[@"OfficialRating"]);
    NSArray *studios = A(dto[@"Studios"]);
    if (studios.count) {
        NSString *s = JFString([studios.firstObject isKindOfClass:[NSDictionary class]] ? studios.firstObject[@"Name"] : studios.firstObject);
        if (s.length) m[@"studio"] = s;
    }
    if (dto[@"CommunityRating"]) m[@"audienceRating"] = dto[@"CommunityRating"];

    NSDictionary *ud = D(dto[@"UserData"]);
    if (ud) {
        m[@"viewCount"] = @(JFInteger(ud[@"PlayCount"]));
        if (ud[@"PlaybackPositionTicks"]) m[@"viewOffset"] = @(JFTicksToMs(ud[@"PlaybackPositionTicks"]));
    }
    NSNumber *myRating = JFUserRating(jfId);
    if (myRating) m[@"userRating"] = myRating;
    else if ([ud[@"IsFavorite"] boolValue]) m[@"userRating"] = @10;

    double runtime = JFTicksToMs(dto[@"RunTimeTicks"]);
    if (runtime > 0) m[@"duration"] = @(runtime);
    if (dto[@"IndexNumber"]) m[@"index"] = @(JFInteger(dto[@"IndexNumber"]));
    if (dto[@"ParentIndexNumber"]) m[@"parentIndex"] = @(JFInteger(dto[@"ParentIndexNumber"]));

    NSInteger unplayed = ud[@"UnplayedItemCount"] ? JFInteger(ud[@"UnplayedItemCount"]) : 0;
    if ([type isEqualToString:@"show"]) {
        // In /Items/Latest Jellyfin puts the episode count in ChildCount; the
        // seasons count is only reliable on the detail response.
        if (detail) m[@"childCount"] = @(JFInteger(dto[@"ChildCount"]));
        NSInteger leaves = JFInteger(dto[@"RecursiveItemCount"]);
        if (leaves > 0) {
            m[@"leafCount"] = @(leaves);
            m[@"viewedLeafCount"] = @(MAX(0, leaves - unplayed));
        }
    } else if ([type isEqualToString:@"season"]) {
        NSInteger leaves = JFInteger(dto[@"ChildCount"]);
        if (leaves > 0) {
            m[@"leafCount"] = @(leaves);
            m[@"viewedLeafCount"] = @(MAX(0, leaves - unplayed));
        }
    } else if ([type isEqualToString:@"collection"]) {
        if (dto[@"ChildCount"]) m[@"childCount"] = @(JFInteger(dto[@"ChildCount"]));
    }

    if (JFString(dto[@"SeriesId"])) m[@"grandparentRatingKey"] = JFString(dto[@"SeriesId"]);
    if (JFString(dto[@"SeasonId"])) m[@"parentRatingKey"] = JFString(dto[@"SeasonId"]);
    if ([type isEqualToString:@"season"] && JFString(dto[@"SeriesId"])) m[@"parentRatingKey"] = JFString(dto[@"SeriesId"]);
    if (JFString(dto[@"SeriesName"])) m[@"grandparentTitle"] = JFString(dto[@"SeriesName"]);
    if ([type isEqualToString:@"season"] && JFString(dto[@"SeriesName"])) m[@"parentTitle"] = JFString(dto[@"SeriesName"]);
    if ([type isEqualToString:@"episode"] && JFString(dto[@"SeasonName"])) m[@"parentTitle"] = JFString(dto[@"SeasonName"]);

    if ([type isEqualToString:@"movie"] || [type isEqualToString:@"show"] || [type isEqualToString:@"collection"]) {
        if (JFString(dto[@"ParentId"])) m[@"librarySectionID"] = JFString(dto[@"ParentId"]);
    }

    NSString *primary = JFPrimaryImage(dto);
    NSString *backdrop = JFBackdropImage(dto);
    NSString *seriesPoster = JFSeriesPoster(dto);
    if (primary) m[@"thumb"] = primary;
    if (backdrop) { m[@"art"] = backdrop; m[@"grandparentArt"] = backdrop; }
    if ((detail || !primary) && [type isEqualToString:@"movie"] && !primary) {
        m[@"guid"] = [@"local://" stringByAppendingString:jfId];
    } else {
        m[@"guid"] = [NSString stringWithFormat:@"jf://%@/%@", type, jfId];
    }
    if ([type isEqualToString:@"episode"] || [type isEqualToString:@"season"]) {
        if (seriesPoster) m[@"grandparentThumb"] = seriesPoster;
        if ([type isEqualToString:@"season"] && seriesPoster) m[@"parentThumb"] = seriesPoster;
    }

    if (A(dto[@"Genres"]).count || A(dto[@"GenreItems"]).count) {
        NSArray *genres = A(dto[@"Genres"]).count ? A(dto[@"Genres"]) : [A(dto[@"GenreItems"]) valueForKey:@"Name"];
        m[@"Genre"] = tagDicts(genres);
    }
    if (detail) {
        NSMutableArray *directors = [NSMutableArray array];
        for (NSDictionary *p in peopleOfType(dto, @"Director"))
            if (JFString(p[@"Name"])) [directors addObject:@{ @"tag": JFString(p[@"Name"]) }];
        if (directors.count) m[@"Director"] = directors;

        NSMutableArray *roles = [NSMutableArray array];
        for (NSDictionary *p in A(dto[@"People"])) {
            NSString *t = JFString(p[@"Type"]);
            if (![t isEqualToString:@"Actor"] && ![t isEqualToString:@"GuestStar"]) continue;
            NSString *name = JFString(p[@"Name"]);
            if (!name.length) continue;
            NSMutableDictionary *r = [NSMutableDictionary dictionary];
            r[@"tag"] = name;
            if (JFString(p[@"Role"])) r[@"role"] = JFString(p[@"Role"]);
            if (JFString(p[@"Id"])) r[@"id"] = JFString(p[@"Id"]);
            NSString *tag = JFString(p[@"PrimaryImageTag"]);
            if (JFString(p[@"Id"]) && tag.length)
                r[@"thumb"] = imagePath(JFString(p[@"Id"]), @"Primary", tag);
            [roles addObject:r];
        }
        if (roles.count) m[@"Role"] = roles;

        NSArray *taglines = A(dto[@"Taglines"]);
        if (taglines.count) {
            NSString *t = JFString(taglines.firstObject);
            if (t.length) m[@"tagline"] = t;
        }
    }

    NSMutableArray *ratings = [NSMutableArray array];
    if (JFNum(dto[@"CommunityRating"]) > 0)
        [ratings addObject:@{ @"image": @"imdb://image.rating", @"value": dto[@"CommunityRating"], @"type": @"audience" }];
    if (JFNum(dto[@"CriticRating"]) > 0) {
        double v = JFNum(dto[@"CriticRating"]) / 10.0;
        [ratings addObject:@{ @"image": v >= 6 ? @"rottentomatoes://image.rating.ripe" : @"rottentomatoes://image.rating.rotten",
                              @"value": @(v), @"type": @"critic" }];
    }
    if (ratings.count) m[@"Rating"] = ratings;

    NSArray *chapters = mapChapters(dto, A(dto[@"MediaSources"]).firstObject);
    if (chapters.count) m[@"Chapter"] = chapters;

    NSArray *media = mapMedia(dto, jfId);
    if (media.count) m[@"Media"] = media;

    return m;
}

NSDictionary *JFItem(NSDictionary *dto) { return mapItem(dto, NO); }
NSDictionary *JFItemDetail(NSDictionary *dto) { return mapItem(dto, YES); }

NSArray *JFItems(NSArray *dtos) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *dto in A(dtos)) {
        NSDictionary *m = JFItem(dto);
        if (m) [out addObject:m];
    }
    return out;
}

NSArray *JFItemsDetail(NSArray *dtos) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *dto in A(dtos)) {
        NSDictionary *m = JFItemDetail(dto);
        if (m) [out addObject:m];
    }
    return out;
}

NSDictionary *JFContainer(NSArray *items, NSInteger total, NSInteger offset) {
    NSArray *list = items ?: @[];
    return [@{ @"size": @(list.count), @"totalSize": @(MAX(total, (NSInteger)list.count)),
               @"offset": @(MAX(offset, 0)), @"Metadata": list } mutableCopy];
}

NSDictionary *JFDirectoryContainer(NSArray *directories) {
    NSArray *list = directories ?: @[];
    return [@{ @"size": @(list.count), @"totalSize": @(list.count), @"offset": @0, @"Directory": list } mutableCopy];
}
