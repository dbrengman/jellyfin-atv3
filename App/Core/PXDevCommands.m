// Plex-specific development commands for the SSH debug channel (DEBUG builds).
//   items [sectionKey | /raw/path]   log sections or items
//   play <ratingKey> [offset]        open the player on top of the stack
//   fetch <url> [METHOD]             HTTP(S) reachability test with the system TLS stack

#ifdef DEBUG
#import "PXDebug.h"
#import "PXBackRow.h"
#import "PXRouter.h"
#import "PXPlex.h"
#import <objc/message.h>
#import "PXServer.h"
#import "PXItem.h"
#import "PXTracks.h"
#import "PXLog.h"
#import <objc/runtime.h>

void PXRegisterDevCommands(void) {
    // methods <Class> [filter]: instance + class methods of a class (and supers with "super").
    PXDebugRegister(@"methods", ^(NSArray *a) {
        if (!a.count) return;
        NSString *f = a.count > 1 ? [a[1] lowercaseString] : nil;
        for (Class c = NSClassFromString(a[0]); c && c != [NSObject class]; c = class_getSuperclass(c)) {
            for (int meta = 0; meta < 2; meta++) {
                unsigned cnt = 0;
                Method *ms = class_copyMethodList(meta ? object_getClass(c) : c, &cnt);
                NSMutableArray *names = [NSMutableArray array];
                for (unsigned k = 0; k < cnt; k++) {
                    NSString *n = NSStringFromSelector(method_getName(ms[k]));
                    if (!f || [n.lowercaseString containsString:f]) [names addObject:[NSString stringWithFormat:@"%@%@<%s>", meta ? @"+" : @"", n, method_getTypeEncoding(ms[k])]];
                }
                free(ms);
                if (names.count) PXLog(@"methods %@: %@", NSStringFromClass(c), [names componentsJoinedByString:@" "]);
            }
        }
    });
    // servers: plex.tv resources of the account (no tokens logged).
    PXDebugRegister(@"servers", ^(NSArray *a) {
        [[PXPlex shared] fetchServers:^(NSArray *servers, NSError *err) {
            PXLog(@"servers: %lu (%@)", (unsigned long)servers.count, err.localizedDescription ?: @"ok");
            for (NSDictionary *r in servers)
                PXLog(@"server: %@ id=%@ owned=%@ presence=%@ product=%@ version=%@ connections=%lu home=%@ source=%@", r[@"name"], [r[@"clientIdentifier"] substringToIndex:MIN((NSUInteger)8, [r[@"clientIdentifier"] length])], r[@"owned"], r[@"presence"],
                      r[@"product"], r[@"productVersion"], (unsigned long)[r[@"connections"] count], r[@"home"], r[@"sourceTitle"]);
        }];
    });
    PXDebugRegister(@"items", ^(NSArray *a) {
        NSString *path = a.count ? ([a[0] hasPrefix:@"/"] ? a[0] : [NSString stringWithFormat:@"/library/sections/%@/all?X-Plex-Container-Start=0&X-Plex-Container-Size=15", a[0]]) : @"/library/sections";
        [[PXPlex shared] get:path done:^(NSDictionary *mc, NSError *err) {
            for (NSDictionary *d in mc[@"Directory"]) PXLog(@"section %@ %@ %@", d[@"key"], d[@"type"], d[@"title"]);
            for (NSDictionary *d in mc[@"Metadata"]) {
                NSDictionary *m = [d[@"Media"] firstObject];
                PXLog(@"item %@ %@ %@ (%@) offset=%@ %@ %@ %@ guid=%@ Guid=%lu thumb=%@ art=%@", d[@"ratingKey"], d[@"type"], d[@"title"], d[@"year"], d[@"viewOffset"],
                      m[@"videoResolution"], m[@"videoCodec"], m[@"audioCodec"], d[@"guid"], (unsigned long)[d[@"Guid"] count], d[@"thumb"], d[@"art"]);
            }
            if (err) PXLog(@"items: %@", err);
        }];
    });
    PXDebugRegister(@"play", ^(NSArray *a) {
        if (!a.count) return;
        PXItem *it = [PXItem itemWithJSON:@{ @"ratingKey": a[0], @"type": @"movie" }];
        id stack = [[PXCls("BRApplicationStackManager") singleton] stack];
        [stack pushController:PXHostControllerForScreen(PXPlayerScreenNew(it, a.count > 1 ? [a[1] doubleValue] : -1))];
    });
    PXDebugRegister(@"open", ^(NSArray *a) {
        if (!a.count) return;
        id stack = [[PXCls("BRApplicationStackManager") singleton] stack];
        [stack pushController:PXHostControllerForScreen(PXScreenForRatingKey(a[0]))];
    });
    // home / link: push the appliance screens directly (main menu included),
    // useful when the TV is not reachable to navigate with the remote.
    PXDebugRegister(@"home", ^(NSArray *a) {
        id stack = [[PXCls("BRApplicationStackManager") singleton] stack];
        [stack pushController:PXHostControllerForScreen(PXHomeScreenNew())];
    });
    PXDebugRegister(@"link", ^(NSArray *a) {
        id stack = [[PXCls("BRApplicationStackManager") singleton] stack];
        [stack pushController:PXHostControllerForScreen(PXLinkScreenNew(nil))];
    });
    // jf [appliance identifier]: open the Jellyfin appliance's root controller
    // directly, to test the real launch path over SSH.
    PXDebugRegister(@"jf", ^(NSArray *a) {
        NSString *ident = a.count ? a[0] : @"merchant.com.jellyfinatv3.frontrow.appliance";
        id mgr = [PXCls("BRApplianceManager") singleton];
        id info = [mgr performSelector:@selector(applianceInfoForApplianceIdentifier:) withObject:ident];
        id app = info ? [mgr performSelector:@selector(applianceForInfo:) withObject:info] : nil;
        id root = [app performSelector:@selector(applianceController)];
        PXLog(@"jf: info=%@ appliance=%@ root=%@", info, app, root);
        if (root) [[[PXCls("BRApplicationStackManager") singleton] stack] pushController:root];
    });
    // menu: the appliance identifiers and what the main menu has loaded.
    PXDebugRegister(@"menu", ^(NSArray *a) {
        id mgr = [PXCls("BRApplianceManager") singleton];
        for (id info in [mgr performSelector:@selector(applianceInfoList)])
            PXLog(@"menu: key=%@ name=%@ principal=%@", [info valueForKey:@"key"], [info valueForKey:@"name"], [info valueForKey:@"principalClassName"]);
        id menu = [(id)PXCls("ATVMainMenuController") performSelector:@selector(mainMenu)];
        PXLog(@"menu: focus=%@ top=%@", [menu performSelector:@selector(focusedGridAppliance)], [menu performSelector:@selector(focusedTopShelfAppliance)]);
        for (id app in [menu performSelector:@selector(otherAppliances)]) {
            id info = [app respondsToSelector:@selector(applianceInfo)] ? [app performSelector:@selector(applianceInfo)] : nil;
            PXLog(@"menu grid: %@ %@", [info performSelector:@selector(key)], [info performSelector:@selector(merchantIdentifier)]);
        }
        for (id app in [menu performSelector:@selector(topShelfAppliances)]) {
            id info = [app respondsToSelector:@selector(applianceInfo)] ? [app performSelector:@selector(applianceInfo)] : nil;
            PXLog(@"menu top: %@ %@", [info performSelector:@selector(key)], [info performSelector:@selector(merchantIdentifier)]);
        }
    });
    // where: the controller stack and the main menu's focused appliance.
    PXDebugRegister(@"where", ^(NSArray *a) {
        PXLog(@"where: stack=%@", [[[[PXCls("BRApplicationStackManager") singleton] stack] controllers] valueForKey:@"class"]);
    });
    // screens: each stack controller and the PXScreen it hosts.
    PXDebugRegister(@"screens", ^(NSArray *a) {
        for (id c in [[[PXCls("BRApplicationStackManager") singleton] stack] controllers]) {
            id s = [c respondsToSelector:@selector(px_screen)] ? [c performSelector:@selector(px_screen)] : nil;
            PXLog(@"screen: %@ %@", NSStringFromClass([c class]), s ? NSStringFromClass([s class]) : @"-");
        }
    });
    // tabs: the home tab bar state (title, shown tab, focus).
    PXDebugRegister(@"tabs", ^(NSArray *a) {
        id home = nil;
        for (id c in [[[PXCls("BRApplicationStackManager") singleton] stack] controllers]) {
            id s = [c respondsToSelector:@selector(px_screen)] ? [c performSelector:@selector(px_screen)] : nil;
            if ([NSStringFromClass([s class]) isEqual:@"PXHomeScreen"]) home = s;
        }
        if (!home) { PXLog(@"tabs: no home"); return; }
        NSArray *tabs = [home valueForKey:@"_tabs"];
        PXLog(@"tabs: index=%@ shown=%@ focused=%@ child=%@ titles=%@",
              [home valueForKey:@"_tabIndex"], [home valueForKey:@"_shownTab"],
              [home valueForKey:@"_tabsFocused"], [home valueForKey:@"_childFocused"],
              [tabs valueForKey:@"title"]);
    });
    // find <text>: open the search screen with a query already typed (UI
    // results without driving the on-screen keyboard).
    PXDebugRegister(@"find", ^(NSArray *a) {
        if (!a.count) return;
        PXScreen *s = PXSearchScreenNew(YES);
        [s setValue:[a[0] mutableCopy] forKey:@"_text"];
        [s performSelector:@selector(updateQuery)];
        [s performSelector:@selector(scheduleSearch)];
        [[[PXCls("BRApplicationStackManager") singleton] stack] pushController:PXHostControllerForScreen(s)];
    });
    // hide <merchant-id>: hide an internet/app-store appliance from the main
    // menu (the same action as the Home Screen "Hide This Item" dialog).
    PXDebugRegister(@"hide", ^(NSArray *a) {
        if (!a.count) return;
        NSString *ident = a[0];
        if ([ident hasPrefix:@"merchant."]) ident = [ident substringFromIndex:9];
        id menu = [(id)PXCls("ATVMainMenuController") performSelector:@selector(mainMenu)];
        id mgr = [PXCls("BRApplianceManager") singleton];
        id info = [mgr performSelector:@selector(applianceInfoForApplianceIdentifier:)
                           withObject:[@"merchant." stringByAppendingString:ident]];
        id app = info ? [mgr performSelector:@selector(applianceForInfo:) withObject:info] : nil;
        BOOL can = NO;
        if (menu && app && [menu respondsToSelector:@selector(_applianceCanBeHidden:)])
            can = ((BOOL (*)(id, SEL, id))objc_msgSend)(menu, @selector(_applianceCanBeHidden:), app);
        PXLog(@"hide: %@ info=%@ app=%@ can=%d", ident, info, app, can);
        if (menu && [menu respondsToSelector:@selector(_hideInternetApplianceWithMerchantIdentifier:)]) {
            ((void (*)(id, SEL, id))objc_msgSend)(menu, @selector(_hideInternetApplianceWithMerchantIdentifier:), ident);
            PXLog(@"hide: sent for %@", ident);
        }
    });
    // unhide <merchant-id>: remove the "hidden" parental-control entry that
    // _hideInternetApplianceWithMerchantIdentifier: wrote, then restart the UI.
    PXDebugRegister(@"unhide", ^(NSArray *a) {
        if (!a.count) return;
        NSString *ident = a[0];
        if ([ident hasPrefix:@"merchant."]) ident = [ident substringFromIndex:9];
        NSString *suffix = [@"internet." stringByAppendingString:ident];
        NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.frontrow"];
        NSArray *arr = [d arrayForKey:@"ParentalControlCategoryAccessModes"];
        NSMutableArray *out = [NSMutableArray array];
        BOOL changed = NO;
        for (NSDictionary *e in arr) {
            NSString *cat = [e isKindOfClass:[NSDictionary class]] ? e[@"BRParentalControlCategory"] : nil;
            if ([cat isKindOfClass:[NSString class]] && [cat hasSuffix:suffix]) { changed = YES; continue; }
            [out addObject:e];
        }
        if (changed) { [d setObject:out forKey:@"ParentalControlCategoryAccessModes"]; [d synchronize]; }
        PXLog(@"unhide: %@ changed=%d remaining=%lu", ident, changed, (unsigned long)out.count);
    });
    // meta <ratingKey>: streams and selected tracks of one item.
    PXDebugRegister(@"meta", ^(NSArray *a) {
        if (!a.count) return;
        [[PXPlex shared].primaryServer metadata:a[0] done:^(NSDictionary *m, NSError *e) {
            PXItem *it = m ? [PXItem itemWithJSON:m] : nil;
            PXLog(@"meta: %@ err=%@ audio=%@ subtitle=%@", it.title, e.localizedDescription,
                  PXShortTrack(it.selectedAudio), PXShortTrack(it.selectedSubtitle));
            for (PXStream *s in it.audioStreams)
                PXLog(@"meta audio: id=%ld %@ %@ default=%@", (long)s.streamID, s.codec, s.displayTitle, s.isDefault ? @"yes" : @"no");
            for (PXStream *s in it.subtitleStreams)
                PXLog(@"meta sub: id=%ld %@ %@ forced=%@", (long)s.streamID, s.codec, s.displayTitle, s.forced ? @"yes" : @"no");
        }];
    });
    // tracks <ratingKey> <audioID> <subtitleID>: store a stream choice (as the
    // audio/subtitle pickers do) without driving the UI.
    PXDebugRegister(@"tracks", ^(NSArray *a) {
        if (a.count < 3) return;
        NSDictionary *part = @{ @"itemId": a[0], @"id": a[0] };
        [[PXPlex shared] selectStreamsForPart:part audio:[a[1] integerValue] subtitle:[a[2] integerValue]
                                         done:^(id j, NSError *e) {
            PXLog(@"tracks: %@ audio=%@ subtitle=%@ err=%@", a[0], a[1], a[2], e.localizedDescription);
        }];
    });
    // saver: is the screensaver showing (no screen capture needed).
    PXDebugRegister(@"saver", ^(NSArray *a) {
        id mgr = [PXCls("ATVScreenSaverManager") singleton];
        BOOL showing = [mgr respondsToSelector:@selector(isScreenSaverShowing)] && ((BOOL (*)(id, SEL))objc_msgSend)(mgr, @selector(isScreenSaverShowing));
        PXLog(@"saver: %@", showing ? @"SHOWING" : @"hidden");
    });
    // pget <path>: GET on the primary server, logs the shape of the answer (no token).
    PXDebugRegister(@"pget", ^(NSArray *a) {
        if (!a.count) return;
        [[PXPlex shared].primaryServer get:a[0] done:^(NSDictionary *mc, NSError *err) {
            NSMutableArray *parts = [NSMutableArray array];
            [mc enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
                if ([v isKindOfClass:[NSArray class]]) [parts addObject:[NSString stringWithFormat:@"%@[%lu]", k, (unsigned long)[v count]]];
                else if (![v isKindOfClass:[NSDictionary class]]) [parts addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
            }];
            PXLog(@"pget %@ -> %@ %@", a[0], err ? err.localizedDescription : @"ok", [parts componentsJoinedByString:@" "]);
        }];
    });
    PXDebugRegister(@"fetch", ^(NSArray *a) {
        if (!a.count) return;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:a[0]]];
        if (a.count > 1) req.HTTPMethod = a[1];
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        NSDate *t0 = [NSDate date];
        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            PXLog(@"fetch %@ -> %ld in %.0f ms err=%@", a[0], (long)[(NSHTTPURLResponse *)r statusCode], -[t0 timeIntervalSinceNow] * 1000, e);
        }] resume];
    });
}
#endif
