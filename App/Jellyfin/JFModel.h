// Mapping between Jellyfin BaseItemDto objects and the Plex-shaped
// dictionaries the screens already know (see PXItem.m). The whole UI speaks
// the Plex vocabulary; this file is the only place that knows Jellyfin names.

#import <Foundation/Foundation.h>

// Fields asked to /Items. Lists are cheap (posters, titles, progress); detail
// adds streams / people / chapters through JFDetailFields().
NSString *JFFields(void);
NSString *JFDetailFields(void);

// Plex-shaped dictionary for one BaseItemDto. JFItemDetail() is the same with
// the "detail" context: Series childCount is then the number of seasons
// (Jellyfin gives episode counts in /Items/Latest for the same field).
NSDictionary *JFItem(NSDictionary *dto);
NSDictionary *JFItemDetail(NSDictionary *dto);
NSArray *JFItems(NSArray *dtos);
NSArray *JFItemsDetail(NSArray *dtos);

// Plex MediaContainer dictionary.
NSDictionary *JFContainer(NSArray *items, NSInteger total, NSInteger offset);
NSDictionary *JFDirectoryContainer(NSArray *directories);

// Small helpers shared with PXServer.
NSString *JFString(id v);
double JFNum(id v);
NSInteger JFInteger(id v);
double JFTicksToMs(id ticks);
NSString *JFLang2(NSString *code);
NSString *JFTypeForDTO(NSDictionary *dto);       // Plex "type" value
NSString *JFPrimaryImage(NSDictionary *dto);     // "/Items/{id}/Images/Primary?tag=…"
NSString *JFBackdropImage(NSDictionary *dto);    // own or parent backdrop
NSString *JFSeriesPoster(NSDictionary *dto);     // series poster of an episode / season

// Audio / subtitle choices remembered per item (Jellyfin AudioStreamIndex /
// SubtitleStreamIndex; subtitle -1 = none).
NSDictionary *JFTrackChoice(NSString *itemId);
void JFSetTrackChoice(NSString *itemId, NSInteger audio, NSInteger subtitle);

// Star rating shown by the detail screen. Jellyfin only knows like / dislike,
// so the numeric value is kept next to it for display.
NSNumber *JFUserRating(NSString *itemId);
void JFSetUserRating(NSString *itemId, NSInteger rating);
