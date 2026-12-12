#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>
#import <substrate.h>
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
static CRNames *displayNames;
static CRNames *Labels(void) {
    @synchronized (identifiers) { return displayNames; }
}
extern "C" void CRInstallHeader(void);
extern "C" void CRRefreshHeaders(void);
extern "C" NSString *CRHeaderName(NSString *raw) {
    if (!raw.length) return nil;
    return [Labels() header:raw];
}
static NSDictionary *searchIndex;
static BOOL searchEnabled;
static NSMutableDictionary *loading;
static char preloadedKey;
static void Refresh(void);

static void RefreshViews(void);

static void Publish(void) {
    if (preparing || !needsPublication || !catalog.ready) return;
    needsPublication = NO;
    preparing = YES;
    NSUInteger generation = preferenceGeneration;
    [catalog buildDisplayWithCompletion:^(NSDictionary *names, CRNames *labels,
                                          NSDictionary *aliases, NSSet *terms, NSDictionary *index) {
        preparing = NO;
        if (generation != preferenceGeneration) { Publish(); return; }
        @synchronized (identifiers) {
            published = names;
            searchAliases = aliases;
            libraryTerms = terms;
            searchIndex = index;
            displayNames = labels;
        }
        __atomic_store_n(&searchEnabled, ![catalog.preferences[@"enabled"] isEqual:@NO], __ATOMIC_RELAXED);
        RefreshViews();
        if (needsPublication) Refresh();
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

// A model may be consumed by a queue, header or search result without
// ever creating a SongCell. Coalesce reads before crossing the main queue.
static void Request(NSString *key, NSString *kind) {
    if (!key.length || !kind.length || [used objectForKey:key]) return;
    [used setObject:kind forKey:key];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (Current(key)) [catalog recordUse:key];
        else Warm(key,kind);
    });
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
    return [Labels() identifierFor:name field:kind];
}

// A stable read-only snapshot covers the common model accessors used by
// library, search, album, playlist, queue and player. Never write to a model.
static NSString *Display(id model, NSString *kind, NSString *value) {
    if (!value.length || !identifiers) return value;
    Remember(model,kind,value);
    NSString *key = CatalogID(model);
    if (!key) return [Labels() text:value field:kind candidate:nil] ?: value;
    Request(key,kind);
    if (![originals objectForKey:key]) [originals setObject:value forKey:key];
    NSString *corrected = [Labels() text:value field:kind candidate:Current(key)[kind]];
    if (!corrected.length || [corrected isEqual:value]) return value;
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
static NSString *StoreID(id obj, NSString *property) {
    id value = Property(obj,property);
    return [value isKindOfClass:NSNumber.class] ? [value stringValue] : String(value);
}

static NSString *StoreName(id model, NSString *original, NSString *field) {
    if (!original.length) return original;
    NSString *identifier = StoreID(model,@"storeID");
    NSDictionary *item = Current(identifier);
    NSString *kind = item[@"kind"] ?: String(Property(model,@"itemKind")).lowercaseString;
    if ([@[@"artist",@"song",@"album"] containsObject:kind]) Request(identifier,kind);
    if (!field) field = kind;
    if (![@[@"artist",@"song",@"album"] containsObject:field]) return original;
    // The artist ID alone identifies only the lead performer. Prefer
    // the song's credit, which also contains guests and collaborators.
    NSString *key = identifier;
    if (![kind isEqual:field]) {
        if ([field isEqual:@"artist"]) key = StoreID(model,@"artistStoreID");
        if ([field isEqual:@"album"]) key = StoreID(model,@"collectionStoreID");
    }
    if (key.length && ![key isEqual:identifier] && !item[field]) Request(key,field);
    NSString *target = item[field] ?: Current(key)[field];
    NSString *result = [Labels() text:original field:field candidate:target] ?: original;
    if (key.length && ([kind isEqual:field] || !CRHasCollaboration(original))) {
        if (![originals objectForKey:key]) [originals setObject:original forKey:key];
        IndexName(field,original,nil,nil,key);
        if (![result isEqual:original]) IndexName(field,result,nil,nil,key);
    }
    return result;
}

%hook MPStoreItemMetadata
- (NSString *)name { return StoreName(self,%orig,nil); }
- (NSString *)artistName { return StoreName(self,%orig,@"artist"); }
- (NSString *)collectionName { return StoreName(self,%orig,@"album"); }
%end

%group CRBacked
%hook CRBackedMetadata
- (NSString *)name { return StoreName(self,%orig,nil); }
- (NSString *)artistName { return StoreName(self,%orig,@"artist"); }
- (NSString *)collectionName { return StoreName(self,%orig,@"album"); }
%end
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

%hook MPStoreLyricsRequest
- (id)newOperationWithResponseHandler:(void (^)(id,NSError *))handler {
    if (!handler) return %orig;
    NSString *identifier = CatalogID(Property(self,@"song"));
    return %orig(^(id response, NSError *error) {
        if (response && !error) {
            NSString *key = identifier ?: CatalogID(response);
            NSString *ttml = String(Property(Property(response,@"lyrics") ?: response,@"TTML"));
            if (key && ttml.length) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
                NSString *language = CRLyricLanguage(ttml);
                if (language.length) dispatch_async(dispatch_get_main_queue(), ^{
                    [catalog learnLanguage:language forID:key];
                });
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
@property (nonatomic) NSUInteger revision;
@end
@implementation CRRow
@end

static NSUInteger revision;

static NSDictionary *Values(UIView *cell, NSString *kind) {
    if ([cell isKindOfClass:UIButton.class]) return @{kind:String([(UIButton *)cell currentTitle])};
    if ([cell isKindOfClass:UILabel.class]) return @{kind:String([(UILabel *)cell text])};
    NSMutableDictionary *values = [@{kind:String(Property(cell,@"title"))} mutableCopy];
    if ([cell respondsToSelector:NSSelectorFromString(@"artistName")])
        values[@"artist"] = String(Property(cell,@"artistName"));
    else if ([cell respondsToSelector:NSSelectorFromString(@"subtitle")])
        values[@"subtitle"] = String(Property(cell,@"subtitle"));
    if ([cell respondsToSelector:NSSelectorFromString(@"albumTitle")])
        values[@"album"] = String(Property(cell,@"albumTitle"));
    return values;
}

static void WriteValue(UIView *cell, NSString *field, NSString *text) {
    if ([cell isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)cell;
        NSAttributedString *old = [button attributedTitleForState:UIControlStateNormal];
        if (old.length) {
            NSMutableAttributedString *title = [old mutableCopy];
            [title replaceCharactersInRange:NSMakeRange(0,title.length) withString:text];
            [button setAttributedTitle:title forState:UIControlStateNormal];
        } else [button setTitle:text forState:UIControlStateNormal];
        return;
    }
    if ([cell isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)cell;
        if (label.attributedText.length) {
            NSMutableAttributedString *title = [label.attributedText mutableCopy];
            [title replaceCharactersInRange:NSMakeRange(0,title.length) withString:text];
            label.attributedText = title;
        } else label.text = text;
        return;
    }
    SEL setter = NSSelectorFromString(field);
    if ([cell respondsToSelector:setter]) ((void (*)(id, SEL, id))objc_msgSend)(cell,setter,text);
}

static void Apply(UIView *cell) {
    CRRow *row = objc_getAssociatedObject(cell, &rowKey);
    if (!row || row.updating || !cell.window || cell.hidden) return;
    if (!CGRectIntersectsRect([cell convertRect:cell.bounds toView:cell.window],cell.window.bounds)) return;
    NSString *kind = row.kind;
    NSDictionary *current = Values(cell,kind);
    if (row.revision == revision && [row.last isEqual:current]) return;
    NSMutableDictionary *raw = [current mutableCopy];
    BOOL sameItem = [row.last[kind] isEqual:current[kind]];
    if (sameItem) {
        for (NSString *k in current)
            if ([row.last[k] isEqual:current[k]] && row.original[k]) raw[k] = row.original[k];
    }
    CRNames *labels = Labels();
    NSString *key = Resolve(kind,raw[kind],raw[@"artist"] ?: @"",raw[@"album"] ?: @"");
    if (key) Request(key,kind);
    NSDictionary *mapped = Current(key);
    NSMutableDictionary *next = [raw mutableCopy];
    for (NSString *field in current) {
        NSString *input = raw[field];
        if (!input.length) continue;
        if ([field isEqual:@"header"] || [field isEqual:@"subtitle"] || [input containsString:@" · "]) {
            next[field] = [labels header:input] ?: input;
            continue;
        }
        // If the model already supplied the preferred spelling, retain its
        // original too. Switching a field off can then restore the same row.
        NSString *identity = [field isEqual:kind] ? key : Resolve(field,input,@"",@"");
        NSString *source = identity ? [originals objectForKey:identity] : nil;
        NSString *candidate = mapped[field] ?: Current(identity)[field];
        if (source.length && [candidate isEqual:input] &&
            (![field isEqual:@"artist"] || CRHasCollaboration(input) == CRHasCollaboration(source))) {
            raw[field] = source;
            input = source;
        }
        next[field] = [labels text:input field:field candidate:candidate] ?: input;
    }
    row.original = raw;
    row.last = next;
    row.revision = revision;
    if ([current isEqual:next]) return;
    row.updating = YES;
    for (NSString *field in next) {
        if ([current[field] isEqual:next[field]]) continue;
        NSString *setter = @"setTitle:";
        if ([field isEqual:@"artist"]) setter = @"setArtistName:";
        if ([field isEqual:@"subtitle"]) setter = @"setSubtitle:";
        if ([field isEqual:@"album"] && [kind isEqual:@"song"]) setter = @"setAlbumTitle:";
        WriteValue(cell,setter,next[field]);
    }
    [cell setNeedsLayout];
    row.updating = NO;
}

static void RefreshViews(void) {
    revision++;
    [UIView performWithoutAnimation:^{
        CRRefreshHeaders();
        for (UIView *v in visible.allObjects) Apply(v);
    }];
}

static void Refresh(void) {
    if (waiting) return;
    waiting = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        waiting = NO;
        if (needsPublication) Publish();
        else if (!preparing) RefreshViews();
    });
}

static void Track(UIView *cell, NSString *kind) {
    if (!cell.window || !catalog) return;
    CRRow *row = objc_getAssociatedObject(cell, &rowKey);
    if (!row || ![row.kind isEqual:kind]) {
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

static void TrackLabels(UIView *view, NSString *kind) {
    if ([view isKindOfClass:UILabel.class] || [view isKindOfClass:UIButton.class]) Track(view,kind);
    else for (UIView *child in view.subviews) TrackLabels(child,kind);
}

// Only observe Music's metadata surfaces. Lyrics, editable fields, search
// queries, playlist names and arbitrary app text are not rewritten.
static void ObserveView(NSString *name, NSString *kind, BOOL children) {
    Class cls = NSClassFromString(name);
    if (!cls || ![cls isSubclassOfClass:UIView.class]) return;
    if (!children && (![cls instancesRespondToSelector:@selector(title)] ||
                      ![cls instancesRespondToSelector:@selector(setTitle:)])) return;
    __block IMP layout = NULL;
    IMP replace = imp_implementationWithBlock(^(UIView *view){
        if (!children) Track(view,kind);
        ((void (*)(id,SEL))layout)(view,@selector(layoutSubviews));
        if (children) TrackLabels(view,kind);
    });
    MSHookMessageEx(cls,@selector(layoutSubviews),replace,&layout);
    if (!children && [cls instancesRespondToSelector:@selector(prepareForReuse)]) {
        __block IMP reuse = NULL;
        IMP reset = imp_implementationWithBlock(^(UIView *view){
            Forget(view);
            ((void (*)(id,SEL))reuse)(view,@selector(prepareForReuse));
        });
        MSHookMessageEx(cls,@selector(prepareForReuse),reset,&reuse);
    }
}

// Player text can change without a layout pass. Only react to labels and
// buttons explicitly registered above or by a player controller.
static void TextChanged(UIView *view) {
    CRRow *row = objc_getAssociatedObject(view,&rowKey);
    if (!row || row.updating || !NSThread.isMainThread) return;
    Apply(view);
}

%hook UILabel
- (void)setText:(NSString *)text { %orig; TextChanged((UIView *)self); }
- (void)setAttributedText:(NSAttributedString *)text { %orig; TextChanged((UIView *)self); }
%end
%hook UIButton
- (void)setTitle:(NSString *)title forState:(UIControlState)state {
    %orig;
    if (state == UIControlStateNormal) TextChanged((UIView *)self);
}
- (void)setAttributedTitle:(NSAttributedString *)title forState:(UIControlState)state {
    %orig;
    if (state == UIControlStateNormal) TextChanged((UIView *)self);
}
%end

static void TrackPlayer(id controller, BOOL compact) {
    id title = Property(controller,compact ? @"nowPlayingItemTitleLabel" : @"titleLabel");
    id credit = Property(controller,compact ? @"nowPlayingItemSecondaryLabel" : @"subtitleButton");
    if ([title isKindOfClass:UILabel.class]) Track(title,@"song");
    if ([credit isKindOfClass:UIButton.class] || [credit isKindOfClass:UILabel.class]) Track(credit,@"artist");
}

%group CRPreview
%hook CRPreviewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *preview = [(UIViewController *)self viewIfLoaded];
    if (preview.window) TrackLabels(preview,@"header");
}
%end
%end

%group CRPlayer
%hook CRPlayingControls
- (void)viewDidLayoutSubviews { %orig; TrackPlayer(self,NO); }
- (void)viewDidAppear:(BOOL)animated { %orig; TrackPlayer(self,NO); }
%end
%end

%group CRMini
%hook CRMiniPlayer
- (void)viewDidLayoutSubviews { %orig; TrackPlayer(self,YES); }
- (void)viewDidAppear:(BOOL)animated { %orig; TrackPlayer(self,YES); }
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
        Class backed = NSClassFromString(@"MusicCore.ModelObjectBackedStoreItemMetadata");
        if (backed) { %init(CRBacked, CRBackedMetadata = backed); }
        Class preview = NSClassFromString(@"MusicApplication.ContextualPreviewViewController");
        if (preview) { %init(CRPreview, CRPreviewController = preview); }
        Class player = NSClassFromString(@"MusicNowPlayingControlsViewController") ?:
                       NSClassFromString(@"MusicApplication.NowPlayingControlsViewController");
        if (player) { %init(CRPlayer, CRPlayingControls = player); }
        Class mini = NSClassFromString(@"MusicApplication.MiniPlayerViewController");
        if (mini) { %init(CRMini, CRMiniPlayer = mini); }
        for (NSString *name in @[@"SongCell",@"FeaturedSongCell"])
            ObserveView([@"MusicApplication." stringByAppendingString:name],@"song",NO);
        for (NSString *name in @[@"AlbumCell",@"CustomRoomAlbumCell"])
            ObserveView([@"MusicApplication." stringByAppendingString:name],@"album",NO);
        for (NSString *name in @[@"SearchResultCell",@"PageHeaderContentView",@"TitleSectionHeaderView",
                                 @"FlowcaseCell",@"FeaturedShowcaseCell",@"MusicVideoHorizontalCell",
                                 @"MusicVideoVerticalCell",@"FeaturedMusicVideoVerticalCell",
                                 @"RankedMusicVideoVerticalCell",@"CustomRoomMusicVideoCell"])
            ObserveView([@"MusicApplication." stringByAppendingString:name],@"header",NO);
        for (NSString *name in @[@"NowPlayingQueueHeaderView",@"NowPlayingAutoPlayHeaderView",
                                 @"NowPlayingHistoryHeaderView",@"SearchHintCell"])
            ObserveView([@"MusicApplication." stringByAppendingString:name],@"header",YES);
        ObserveView(@"_TtCC16MusicApplication24ArtistListViewController4Cell",@"artist",YES);
        ObserveView(@"_TtCVE16MusicApplicationCSo13MPModelArtist17ListConfiguration4View",@"artist",YES);
        int token;
        notify_register_dispatch("cn.xpwn.correct.changed", &token, dispatch_get_main_queue(), ^(int unused) {
            CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
            preferenceGeneration++;
            [used removeAllObjects];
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
