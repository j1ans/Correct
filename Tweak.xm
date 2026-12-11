#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import "CRCatalog.h"
#import "CRSearch.h"
#if CR_ROOTLESS
#import <rootless.h>
#elif CR_ROOTHIDE
#import <roothide.h>
#endif


static CRCatalog *catalog;
static NSCache *identifiers, *originals, *used;
static NSHashTable<UIView *> *visible;
static BOOL waiting, needsPublication, preparing;
static NSUInteger preferenceGeneration;
static NSDictionary *published, *searchAliases;
static NSSet *libraryTerms;
static NSDictionary *headerNames;
extern "C" void CRInstallHeader(void);
extern "C" void CRRefreshHeaders(void);
extern "C" NSString *CRHeaderName(NSString *raw) {
    if (!raw.length) return nil;
    @synchronized (identifiers) {
        NSString *result = headerNames[raw];
        return result.length ? result : nil;
    }
}
static NSDictionary *searchIndex;
static BOOL searchEnabled;
static NSMutableDictionary *loading;
static char preloadedKey;
static void Refresh(void);

static BOOL Scrolling(void) {
    for (UIView *view in visible.allObjects) {
        if (!view.window) continue;
        for (UIView *v = view.superview; v; v = v.superview) {
            if (![v isKindOfClass:UIScrollView.class]) continue;
            UIScrollView *scroll = (UIScrollView *)v;
            if (scroll.dragging || scroll.decelerating || scroll.tracking) return YES;
        }
    }
    return NO;
}

static void Publish(void) {
    if (preparing || !needsPublication || !catalog.ready) return;
    if (Scrolling()) { Refresh(); return; }
    needsPublication = NO;
    preparing = YES;
    NSUInteger generation = preferenceGeneration;
    [catalog buildDisplayWithCompletion:^(NSDictionary *names, NSDictionary *headers,
                                          NSDictionary *aliases, NSSet *terms, NSDictionary *index) {
        preparing = NO;
        if (generation != preferenceGeneration) { Publish(); return; }
        @synchronized (identifiers) {
            published = names;
            searchAliases = aliases;
            libraryTerms = terms;
            searchIndex = index;
            headerNames = headers;
        }
        __atomic_store_n(&searchEnabled, ![catalog.preferences[@"enabled"] isEqual:@NO], __ATOMIC_RELAXED);
        Refresh();
    }];
}

static NSDictionary *Current(NSString *identifier) {
    if (!identifier) return nil;
    @synchronized (identifiers) { return published[identifier]; }
}

static void Warm(NSString *identifier, NSString *kind) {
    if (!identifier.length || !kind.length || [catalog.preferences[@"enabled"] isEqual:@NO]) return;
    if (loading.count >= 1500 && !loading[identifier]) [loading removeObjectForKey:loading.allKeys.firstObject];
    if (![catalog namesForID:identifier kind:kind]) loading[identifier] = kind;
    else [loading removeObjectForKey:identifier];
}

static void ContinueLoading(void) {
    needsPublication = YES;
    for (NSString *key in loading.allKeys) Warm(key, loading[key]);
    if (!published) Publish(); else Refresh();
}
static char rowKey, modelKey;
static NSString *const domain = @"cn.xpwn.correct";

static NSDictionary *Preferences(void) {
    NSString *path = @"/var/mobile/Library/Preferences/cn.xpwn.correct.plist";
    NSDictionary *settings = nil;
#if CR_ROOTLESS
    settings = [NSDictionary dictionaryWithContentsOfFile:ROOT_PATH_NS_VAR(path)];
#elif CR_ROOTHIDE
    const char *resolved = jbroot(path.fileSystemRepresentation);
    if (resolved) settings = [NSDictionary dictionaryWithContentsOfFile:@(resolved)];
#endif
    return settings ?: [NSDictionary dictionaryWithContentsOfFile:path] ?:
        [NSUserDefaults.standardUserDefaults persistentDomainForName:domain] ?: @{};
}

// Access only object-valued selectors. Some partially loaded MPModelObjects
// raise an exception on optional relationships, which need not be present.
static id Property(id obj, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    @try {
        if (![obj respondsToSelector:sel]) return nil;
        const char *type = [obj methodSignatureForSelector:sel].methodReturnType;
        if (type && type[0] == '@')
            return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
    } @catch (NSException *e) {}
    return nil;
}

static NSString *CatalogID(id obj) {
    id ids = Property(obj, @"identifiers");
    for (NSString *key in @[@"storeAdamID", @"subscriptionAdamID", @"purchasedAdamID"]) {
        SEL sel = NSSelectorFromString(key);
        if (![ids respondsToSelector:sel]) continue;
        const char *type = [ids methodSignatureForSelector:sel].methodReturnType;
        if (!type || type[0] != 'q') continue;
        long long n = ((long long (*)(id, SEL))objc_msgSend)(ids, sel);
        if (n > 0) return @(n).stringValue;
    }
    return nil;
}

static NSString *String(id name) { return [name isKindOfClass:NSString.class] ? name : @""; }

static void IndexName(NSString *kind, NSString *name, NSString *artist, NSString *album, NSString *identifier) {
    if (!name.length || !identifier) return;
    NSArray *key = @[kind,name,artist ?: @"",album ?: @""];
    @synchronized (identifiers) {
        NSString *previous = [identifiers objectForKey:key];
        // Two different recordings with the same title require a stronger key.
        [identifiers setObject:(!previous || [previous isEqual:identifier]) ? identifier : @"" forKey:key];
    }
}

static void Remember(id model, NSString *kind, NSString *name) {
    if (!identifiers || !name.length || [objc_getAssociatedObject(model, &modelKey) isEqual:name]) return;
    NSString *identifier = CatalogID(model);
    if (!identifier) return;
    objc_setAssociatedObject(model, &modelKey, name, OBJC_ASSOCIATION_COPY_NONATOMIC);
    IndexName(kind,name,nil,nil,identifier);
    if ([kind isEqual:@"artist"]) return;
    NSString *artist = String(Property(Property(model,@"artist"),@"name"));
    NSString *album = [kind isEqual:@"song"] ? String(Property(Property(model,@"album"),@"title")) : @"";
    if (artist.length) IndexName(kind,name,artist,nil,identifier);
    if (album.length) IndexName(kind,name,nil,album,identifier);
    if (artist.length && album.length) IndexName(kind,name,artist,album,identifier);
}

static NSString *Resolve(NSString *kind, NSString *name, NSString *artist, NSString *album) {
    if (!name.length) return nil;
    for (NSArray *key in @[@[kind,name,artist,album], @[kind,name,artist,@""],
                            @[kind,name,@"",album], @[kind,name,@"",@""]]) {
        NSString *identifier = [identifiers objectForKey:key];
        if (identifier.length) return identifier;
    }
    return nil;
}

// A stable read-only snapshot covers the common model accessors used by
// library, search, album, playlist, queue and player. Never write to a model.
static NSString *Display(id model, NSString *kind, NSString *value) {
    if (!value.length || !identifiers) return value;
    Remember(model,kind,value);
    NSString *key = CatalogID(model);
    if (!key) return value;
    NSString *corrected = Current(key)[kind];
    if (![originals objectForKey:key]) [originals setObject:value forKey:key];
    if (corrected.length && ![used objectForKey:key]) {
        [used setObject:@YES forKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{ [catalog recordUse:key]; });
    }
    if (!corrected.length || [corrected isEqual:value]) return value;
    if ([kind isEqual:@"artist"] && [value containsString:@" & "] && ![corrected containsString:@" & "]) return value;
    IndexName(kind,corrected,nil,nil,key);
    return corrected;
}

// Read small slices from Music's own sectioned results. Only extract IDs
// from playlist entries. Do not materialize an entire library on first paint.
static void Preload(id collection, NSInteger index, NSInteger total) {
    if (!collection || index >= total || [catalog.preferences[@"enabled"] isEqual:@NO]) return;
    NSInteger end = MIN(total,index+30);
    @try {
        for (NSInteger i=index; i<end; i++) {
            NSIndexPath *path = [NSIndexPath indexPathForItem:i inSection:0];
            id obj = ((id (*)(id,SEL,id))objc_msgSend)(collection,NSSelectorFromString(@"itemAtIndexPath:"),path);
            if ([obj isKindOfClass:NSClassFromString(@"MPModelGenericObject")]) obj = Property(obj,@"innermostModelObject");
            if (![obj isKindOfClass:NSClassFromString(@"MPModelPlaylistEntry")]) return;
            id song = Property(obj,@"song");
            if (song) Warm(CatalogID(song),@"song");
        }
    } @catch (NSException *e) { return; }
    if (end < total) {
        __weak id weakCollection = collection;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            Preload(weakCollection,end,total);
        });
    }
}

// The library can store a Japanese alias for one recording and an English
// alias for another. Add hits from the same playlist's catalog IDs, preserving
// Apple Music's native results, order, duplicates and entry objects.
@interface CRSections : NSObject <NSCopying>
- (id)firstSection;
- (NSInteger)numberOfSections;
- (NSInteger)numberOfItemsInSection:(NSInteger)index;
- (id)itemAtIndexPath:(NSIndexPath *)path;
- (void)appendSection:(id)section;
- (void)appendItem:(id)item;
@end

static NSCache *playlists;

static char mergedKey;

static id PlaylistKey(id request) {
    NSArray *allowed = Property(request,@"allowedSectionIdentifiers");
    NSArray *containers = Property(request,@"scopedContainers");
    if (allowed.count != 1 && containers.count != 1) return nil;
    if (![request respondsToSelector:@selector(itemClass)]) return nil;
    Class kind = ((Class (*)(id,SEL))objc_msgSend)(request,@selector(itemClass));
    if (kind != NSClassFromString(@"MPModelPlaylistEntry")) return nil;
    id ids = containers.count == 1 ? Property(containers.firstObject,@"identifiers") : allowed.firstObject;
    // Music uses allowedSectionIdentifiers for one path and scopedContainers
    // for the library screen. Both must resolve to the same playlist identity.
    id library = Property(ids,@"library");
    id persistent = nil;
    @try {
        if ([library respondsToSelector:NSSelectorFromString(@"persistentID")])
            persistent = [library valueForKey:@"persistentID"];
    } @catch (NSException *e) {}
    if ([persistent unsignedLongLongValue]) return @[@"playlist",persistent];
    return ids;
}

static id Entry(CRSections *rows, NSInteger i) {
    return [rows itemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0]];
}

static CRSections *PlaylistResults(id response, CRSections *native) {
    if (!native || !__atomic_load_n(&searchEnabled,__ATOMIC_RELAXED)) return native;
    CRSections *cached = objc_getAssociatedObject(response,&mergedKey);
    if (cached) return cached;
    id request = Property(response,@"request");
    id key = PlaylistKey(request);
    if (!key) return native;
    NSString *text = String(Property(request,@"filterText"));
    if (!text.length) text = String(Property(request,@"sectionFilterText"));
    if (!text.length) {
        if (native.numberOfSections == 1 && native.firstSection) [playlists setObject:native forKey:key];
        return native;
    }
    CRSections *source = [playlists objectForKey:key];
    if (!source || source == native || native.numberOfSections > 1) return native;
    NSDictionary *index;
    @synchronized (identifiers) { index = searchIndex; }
    if (!index.count) return native;
    NSInteger count = [source numberOfItemsInSection:0];
    NSInteger n = native.numberOfSections ? [native numberOfItemsInSection:0] : 0;
    if (count <= n || count < 1) return native;
    NSMutableSet *matches = [NSMutableSet new];
    for (NSInteger i=0;i<n;i++) {
        id identifiers = Property(Entry(native,i),@"identifiers");
        if (!identifiers) return native;
        [matches addObject:identifiers];
    }
    NSString *query = CRFold(text);
    if (!query.length) return native;
    CRSections *combined = [NSClassFromString(@"MPMutableSectionedCollection") new];
    if (![combined respondsToSelector:@selector(appendItem:)] || ![combined respondsToSelector:@selector(appendSection:)]) return native;
    [combined appendSection:source.firstSection];
    NSUInteger added = 0;
    for (NSInteger i=0; i<count; i++) {
        id entry = Entry(source,i);
        id identity = Property(entry,@"identifiers");
        if (identity && [matches containsObject:identity]) {
            [combined appendItem:entry];
            [matches removeObject:identity];
            continue;
        }
        NSString *song = CatalogID(Property(entry,@"song"));
        if (song && [index[song] containsString:query]) {
            [combined appendItem:entry];
            added++;
        }
    }
    if (!added || matches.count) return native;
    CRSections *result = [combined copy];
    objc_setAssociatedObject(response,&mergedKey,result,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

%hook MPModelResponse
- (id)results {
    id results = %orig;
    @try { results = PlaylistResults(self, results); }
    @catch (NSException *exception) { return results; }
    if (!results || !catalog || objc_getAssociatedObject(results,&preloadedKey) ||
        ![results respondsToSelector:NSSelectorFromString(@"numberOfItemsInSection:")] ||
        ![results respondsToSelector:NSSelectorFromString(@"itemAtIndexPath:")]) return results;
    objc_setAssociatedObject(results,&preloadedKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            NSInteger sections = ((NSInteger (*)(id,SEL))objc_msgSend)(results,NSSelectorFromString(@"numberOfSections"));
            if (sections != 1) return;
            NSInteger count = ((NSInteger (*)(id,SEL,NSInteger))objc_msgSend)(results,NSSelectorFromString(@"numberOfItemsInSection:"),0);
            if (count > 0) Preload(results,0,count);
        } @catch (NSException *e) {}
    });
    return results;
}
%end

// Store pages are built from MPStoreItemMetadata before MPModelSong and
// MPModelArtist exist. Resolve those names by catalog ID at the same boundary.
static NSString *StoreName(id model, NSString *original, BOOL artist) {
    if (!original.length) return original;
    id value = Property(model,artist ? @"artistStoreID" : @"storeID");
    NSString *key = [value isKindOfClass:NSNumber.class] ? [value stringValue] : String(value);
    if (!key.length) return original;
    NSDictionary *names = Current(key);
    if (!names && ![used objectForKey:key]) {
        NSString *kind = artist ? @"artist" : String(Property(model,@"itemKind")).lowercaseString;
        if ([@[@"artist",@"song",@"album"] containsObject:kind]) {
            [used setObject:@YES forKey:key];
            dispatch_async(dispatch_get_main_queue(), ^{ Warm(key,kind); });
        }
    }
    NSString *field = artist ? @"artist" : names[@"kind"];
    NSString *replacement = field ? names[field] : nil;
    if (artist && [original containsString:@" & "] && ![replacement containsString:@" & "]) return original;
    return replacement.length ? replacement : original;
}

%hook MPStoreItemMetadata
- (NSString *)name { return StoreName(self,%orig,NO); }
- (NSString *)artistName { return StoreName(self,%orig,YES); }
%end

%hook MPModelSong
- (NSString *)title {
    NSString *value = %orig;
    return Display(self, @"song", value);
}
%end

%hook MPModelArtist
- (NSString *)name {
    NSString *value = %orig;
    return Display(self, @"artist", value);
}
%end

%hook MPModelAlbum
- (NSString *)title {
    NSString *value = %orig;
    return Display(self, @"album", value);
}
%end

static NSString *Language(NSString *ttml) {
    if (!ttml.length) return nil;
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
              @"<tt[[:space:]][^>]*?xml:lang=['\"]([a-zA-Z-]+)['\"]" options:0 error:nil];
    });
    NSTextCheckingResult *match = [pattern firstMatchInString:ttml options:0 range:NSMakeRange(0,MIN(ttml.length,2048))];
    return match ? [ttml substringWithRange:[match rangeAtIndex:1]] : nil;
}

%hook MPStoreLyricsRequest
- (id)newOperationWithResponseHandler:(void (^)(id,NSError *))handler {
    if (!handler) return %orig;
    NSString *identifier = CatalogID(Property(self,@"song"));
    return %orig(^(id response, NSError *error) {
        if (response && !error) {
            NSString *key = identifier ?: CatalogID(response);
            NSString *language = Language(String(Property(Property(response,@"lyrics") ?: response,@"TTML")));
            if (key && language) dispatch_async(dispatch_get_main_queue(), ^{
                [catalog learnLanguage:language forID:key];
            });
        }
        handler(response,error);
    });
}
%end

@interface CRRow : NSObject
@property (nonatomic, copy) NSString *kind;
@property (nonatomic, copy) NSDictionary *original;
@property (nonatomic, copy) NSDictionary *last;
@property (nonatomic) BOOL updating;
@end
@implementation CRRow
@end

static NSDictionary *Values(UIView *cell, NSString *kind) {
    if ([cell isKindOfClass:UIButton.class]) return @{kind:String([(UIButton *)cell currentTitle])};
    if ([cell isKindOfClass:UILabel.class]) return @{kind:String([(UILabel *)cell text])};
    NSString *title = String(Property(cell,@"title"));
    NSString *artist = String(Property(cell,@"artistName"));
    if ([kind isEqual:@"artist"]) return @{@"artist":artist.length ? artist : title};
    if ([kind isEqual:@"album"]) return @{@"album":title,@"artist":artist};
    return @{@"song":title,@"artist":artist,@"album":String(Property(cell,@"albumTitle"))};
}

static void Apply(UIView *cell) {
    CRRow *row = objc_getAssociatedObject(cell, &rowKey);
    if (!row || row.updating || !cell.window || cell.hidden) return;
    if (!CGRectIntersectsRect([cell convertRect:cell.bounds toView:cell.window],cell.window.bounds)) return;
    NSDictionary *current = Values(cell,row.kind);
    NSMutableDictionary *raw = [current mutableCopy];
    for (NSString *k in current) {
        if ([row.last[k] isEqual:current[k]] && row.original[k]) raw[k] = row.original[k];
    }
    NSString *kind = row.kind;
    NSString *key = Resolve(kind,raw[kind],raw[@"artist"] ?: @"",raw[@"album"] ?: @"");
    if (!key) return;
    if (!row.last || ![row.last[kind] isEqual:current[kind]]) Warm(key,kind);
    NSDictionary *mapped = Current(key);
    NSString *original = [originals objectForKey:key];
    if (original.length && [mapped[kind] isEqual:raw[kind]]) raw[kind] = original;
    row.original = raw;
    NSMutableDictionary *next = [raw mutableCopy];
    for (NSString *k in current) {
        if (![raw[k] length] || ![mapped[k] length]) continue;
        // Artist-page cells also use this field for an album and release year.
        if ([k isEqual:@"artist"] && [raw[k] containsString:@" · "]) {
            NSRange split = [raw[k] rangeOfString:@" · " options:NSBackwardsSearch];
            NSString *credit = [raw[k] substringToIndex:split.location];
            NSString *name = CRHeaderName(credit);
            if ([credit containsString:@" & "] && [mapped[k] containsString:@" & "]) name = mapped[k];
            if (name.length) next[k] = [name stringByAppendingString:[raw[k] substringFromIndex:split.location]];
            continue;
        }
        // Retain joint credits when the catalog supplies only a single artist.
        if ([k isEqual:@"artist"] && [raw[k] containsString:@" & "] && ![mapped[k] containsString:@" & "]) continue;
        next[k] = mapped[k];
    }
    row.last = next;
    if ([current isEqual:next]) return;
    row.updating = YES;
    for (NSString *k in next) {
        if ([current[k] isEqual:next[k]]) continue;
        if ([cell isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)cell;
            NSAttributedString *old = [button attributedTitleForState:UIControlStateNormal];
            if (old.length) {
                NSAttributedString *title = [[NSAttributedString alloc] initWithString:next[k]
                    attributes:[old attributesAtIndex:0 effectiveRange:NULL]];
                [button setAttributedTitle:title forState:UIControlStateNormal];
            } else [button setTitle:next[k] forState:UIControlStateNormal];
            continue;
        }
        if ([cell isKindOfClass:UILabel.class]) {
            [(UILabel *)cell setText:next[k]];
            continue;
        }
        NSString *setter = @"setTitle:";
        if ([k isEqual:@"artist"] && [cell respondsToSelector:NSSelectorFromString(@"setArtistName:")])
            setter = @"setArtistName:";
        if ([k isEqual:@"album"] && [kind isEqual:@"song"]) setter = @"setAlbumTitle:";
        SEL sel = NSSelectorFromString(setter);
        if ([cell respondsToSelector:sel]) ((void (*)(id, SEL, id))objc_msgSend)(cell,sel,next[k]);
    }
    [cell setNeedsLayout];
    row.updating = NO;
}

static void Refresh(void) {
    if (waiting) return;
    waiting = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 70*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        waiting = NO;
        if (Scrolling()) { Refresh(); return; }
        Publish();
        CRRefreshHeaders();
        for (UIView *v in visible.allObjects) Apply(v);
    });
}

static void Track(UIView *cell, NSString *kind) {
    if (!cell.window || !catalog) return;
    CRRow *row = objc_getAssociatedObject(cell, &rowKey);
    if (!row) {
        row = [CRRow new];
        row.kind = kind;
        objc_setAssociatedObject(cell, &rowKey, row, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [visible addObject:cell];
    }
    if (!row.updating) Apply(cell);
}
static void Forget(UIView *cell) {
    [visible removeObject:cell];
    objc_setAssociatedObject(cell, &rowKey, nil, OBJC_ASSOCIATION_ASSIGN);
}

%group CRSongs
%hook CRSongCell
- (void)layoutSubviews { Track((UIView *)self,@"song"); %orig; }
- (void)didMoveToWindow { %orig; Track((UIView *)self,@"song"); }
- (void)prepareForReuse { Forget((UIView *)self); %orig; }
%end
%end

%group CRAlbums
%hook CRAlbumCell
- (void)layoutSubviews { Track((UIView *)self,@"album"); %orig; }
- (void)didMoveToWindow { %orig; Track((UIView *)self,@"album"); }
- (void)prepareForReuse { Forget((UIView *)self); %orig; }
%end
%end

static void TrackArtistLabels(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) Track(view,@"artist");
    else for (UIView *child in view.subviews) TrackArtistLabels(child);
}

%group CRArtists
%hook CRArtistCell
- (void)layoutSubviews { %orig; TrackArtistLabels((UIView *)self); }
%end
%end

%group CRPlayer
%hook CRPlayingControls
- (void)viewDidLayoutSubviews {
    %orig;
    id title = Property(self,@"titleLabel");
    id artist = Property(self,@"subtitleButton");
    if ([title isKindOfClass:UILabel.class]) Track(title,@"song");
    if ([artist isKindOfClass:UIButton.class]) Track(artist,@"artist");
}
%end
%end

%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    if (needsPublication && [NSStringFromClass(self.class) containsString:@"MusicApplication"]) Publish();
    %orig;
}
%end

%group CRMini
%hook CRMiniPlayer
- (void)viewDidLayoutSubviews {
    %orig;
    id label = Property(self,@"nowPlayingItemTitleLabel");
    if ([label isKindOfClass:UILabel.class]) Track(label,@"song");
}
%end
%end

// Keep the original operation, scopes, filters, response identity and ordering.
// Only translate the local query string. Do not touch UISearchBar or the store.
static NSString *LibraryTerm(NSString *text) {
    if (!text.length || !__atomic_load_n(&searchEnabled,__ATOMIC_RELAXED)) return text;
    NSDictionary *aliases;
    NSSet *terms;
    @synchronized (identifiers) { aliases = searchAliases; terms = libraryTerms; }
    return CRLibraryTerm(text,aliases,terms);
}

%hook MPModelLibrarySearchRequest
- (void)setSearchString:(NSString *)value { %orig(LibraryTerm(value)); }
%end

%hook MPModelLibraryRequest
- (void)setFilterText:(NSString *)value { %orig(LibraryTerm(value)); }
- (void)setSectionFilterText:(NSString *)value { %orig(LibraryTerm(value)); }
%end

%ctor {
    @autoreleasepool {
        playlists = [NSCache new];
        playlists.countLimit = 3;
        originals = [NSCache new];
        originals.countLimit = 5000;
        used = [NSCache new];
        used.countLimit = 5000;
        identifiers = [NSCache new];
        identifiers.countLimit = 12000;
        visible = [NSHashTable weakObjectsHashTable];
        loading = [NSMutableDictionary new];
        NSURL *folder = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        catalog = [[CRCatalog alloc] initWithCacheURL:[folder URLByAppendingPathComponent:@"cn.xpwn.correct/catalog-v1.plist"] lookup:nil];
        catalog.preferences = Preferences();
        catalog.didChange = ^{ ContinueLoading(); };
        %init;
        CRInstallHeader();
        Class song = NSClassFromString(@"MusicApplication.SongCell");
        Class album = NSClassFromString(@"MusicApplication.AlbumCell");
        Class artist = NSClassFromString(@"_TtCC16MusicApplication24ArtistListViewController4Cell");
        Class player = NSClassFromString(@"MusicApplication.NowPlayingControlsViewController");
        if (player) { %init(CRPlayer, CRPlayingControls = player); }
        Class mini = NSClassFromString(@"MusicApplication.MiniPlayerViewController");
        if (song) { %init(CRSongs, CRSongCell = song); }
        if (album) { %init(CRAlbums, CRAlbumCell = album); }
        if (artist) { %init(CRArtists, CRArtistCell = artist); }
        if (mini) { %init(CRMini, CRMiniPlayer = mini); }
        int token;
        notify_register_dispatch("cn.xpwn.correct.changed", &token, dispatch_get_main_queue(), ^(int unused) {
            CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
            preferenceGeneration++;
            catalog.preferences = Preferences();
            needsPublication = YES;
            Publish();
            for (UIView *cell in visible.allObjects) {
                CRRow *row = objc_getAssociatedObject(cell,&rowKey);
                NSDictionary *raw = row.original;
                Warm(Resolve(row.kind,raw[row.kind],raw[@"artist"] ?: @"",raw[@"album"] ?: @""),row.kind);
            }
            Refresh();
        });
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { [catalog flush]; }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { [used removeAllObjects]; Publish(); Refresh(); }];
    }
}
