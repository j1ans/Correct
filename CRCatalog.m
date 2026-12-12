#import "CRCatalog.h"
#import "CRRegions.h"
#import "CRSearch.h"

static NSString *String(id s) { return [s isKindOfClass:NSString.class] ? s : @""; }
static NSString *Number(id n) {
    return [n isKindOfClass:NSNumber.class] && [n longLongValue] > 0 ? [n stringValue] : nil;
}
static BOOL Has(NSString *s, NSString *range) {
    return s.length && [s rangeOfString:range options:NSRegularExpressionSearch].location != NSNotFound;
}
static BOOL Han(NSString *s) { return Has(s, @"[一-鿿]"); }

// Read sung lines only. Translations, phonetic text, backing vocals and
// metadata may be in a different language from the lead vocal.
@interface CRLyricReader : NSObject <NSXMLParserDelegate> {
    NSUInteger _skip, _lines, _japaneseLines, _kana, _lineKana;
    BOOL _body, _paragraph, _hasText;
    NSString *_hint;
}
- (NSString *)language;
@end

@implementation CRLyricReader
- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)element namespaceURI:(NSString *)uri
 qualifiedName:(NSString *)qualified attributes:(NSDictionary<NSString *,NSString *> *)attributes {
    if (_skip) { _skip++; return; }
    NSString *tag = [element componentsSeparatedByString:@":"].lastObject;
    if ([tag isEqual:@"tt"]) { _hint = attributes[@"xml:lang"]; return; }
    if ([tag isEqual:@"body"]) { _body = YES; return; }
    NSString *role = attributes[@"ttm:role"] ?: attributes[@"role"];
    if (!_body || [tag isEqual:@"translation"] || [tag isEqual:@"transliteration"] ||
        (role && [@[@"x-bg",@"x-translation",@"x-roman",@"x-transliteration"] containsObject:role])) {
        _skip = 1;
        return;
    }
    if ([tag isEqual:@"p"]) { _paragraph = YES; _hasText = NO; _lineKana = 0; }
}
- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)text {
    if (!_paragraph || _skip) return;
    NSCharacterSet *letters = NSCharacterSet.letterCharacterSet;
    for (NSUInteger i=0; i<text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (!_hasText && [letters characterIsMember:c]) _hasText = YES;
        if ((c>=0x3041 && c<=0x3096) || (c>=0x30a1 && c<=0x30fa)) _lineKana++;
    }
}
- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)element namespaceURI:(NSString *)uri
 qualifiedName:(NSString *)qualified {
    if (_skip) { _skip--; return; }
    NSString *tag = [element componentsSeparatedByString:@":"].lastObject;
    if ([tag isEqual:@"body"]) _body = NO;
    if (![tag isEqual:@"p"] || !_paragraph) return;
    _paragraph = NO;
    if (!_hasText) return;
    _lines++;
    _kana += _lineKana;
    if (_lineKana) _japaneseLines++;
}
- (NSString *)language {
    NSString *base = [_hint.lowercaseString componentsSeparatedByString:@"-"].firstObject;
    if ((!base.length || [base isEqual:@"en"] || [base isEqual:@"und"]) &&
        _japaneseLines >= 3 && _japaneseLines * 2 > _lines && _kana >= 8) return @"ja";
    return base;
}
@end

NSString *CRLyricLanguage(NSString *ttml) {
    if (!ttml.length || ttml.length > 1000000) return nil;
    CRLyricReader *reader = [CRLyricReader new];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[ttml dataUsingEncoding:NSUTF8StringEncoding]];
    parser.shouldResolveExternalEntities = NO;
    parser.delegate = reader;
    return [parser parse] ? reader.language : nil;
}

static NSString *Language(NSDictionary *record) {
    NSString *hint = record[@"lang"];
    NSDictionary *jp = record[@"jp"], *us = record[@"us"], *hk = record[@"hk"];
    NSString *genre = [NSString stringWithFormat:@"%@ %@ %@", jp[@"genre"],us[@"genre"],hk[@"genre"]].lowercaseString;
    // Old caches only retained xml:lang. Require both a Japanese title
    // containing hiragana and a matching genre before overriding that tag.
    BOOL japaneseGenre = Has(genre, @"j-pop|j-rock|anime|アニメ|歌謡曲|日本流行|演歌");
    if ([hint isEqual:@"en"] && japaneseGenre && Has(String(jp[@"song"]), @"[ぁ-ゖ]")) return @"ja";
    if (hint.length && ![hint isEqual:@"zh"])
        return [@[@"en",@"ja",@"yue",@"ko"] containsObject:hint] ? hint : @"other";
    if (Has(genre, @"cantopop|香港流行|広東|粵語|粤语|廣東歌")) return @"yue";
    if (hint || Has(genre, @"mandopop|マンド|国语|國語|華語|华语|chinese")) return @"zh";
    if (Has(genre, @"k-pop|韓国|韓語|韩国")) return @"ko";
    if (japaneseGenre) return @"ja";
    NSDictionary *base = jp[@"kind"] ? jp : (us[@"kind"] ? us : hk);
    NSString *title = String(base[@"song"]).length ? base[@"song"] : String(base[@"album"]);
    NSString *artist = String(base[@"artist"]);
    if (Has(title, @"[가-힣]") || Has(artist, @"[가-힣]")) return @"ko";
    if (Has(title, @"[ぁ-ゖ]") || Has(artist, @"[ぁ-ゖ]")) return @"ja";
    // Katakana by itself is often a Japanese localization of a Western artist.
    NSString *international = String(us[@"song"] ?: us[@"album"] ?: hk[@"song"] ?: hk[@"album"]);
    if (Han(international)) return Has(international, @"[ぁ-ヿ]") ? @"ja" : @"zh";
    if (Han(title) || Han(artist)) {
        if (Han(title) && (Han(artist) || Has(title, @"[ァ-ヿ]")) && international.length) return @"ja";
        if (Han(String(hk[@"song"])) || Han(String(hk[@"artist"]))) return @"zh";
        if (Han(title) && Has(artist, @"[ァ-ヿ]")) return @"zh";
        return @"ja";
    }
    if (Has(genre, @"latin|francophone|french|deutsch|bollywood|arabic") ||
        Has(title, @"[А-яء-يก-๙]")) return @"other";
    return @"en";
}

static NSString *Chinese(NSString *s, NSString *region) {
    if (!Han(s)) return s;
    NSMutableString *text = [s mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)text, NULL, CFSTR("Traditional-Simplified"), ![region isEqual:@"cn"]);
    return text;
}

// An edition exclusive to Japan can have its own song ID. Require the same
// artist, date, disc and track positions plus a close duration and album.
static NSSet *AlbumWords(NSString *album) {
    NSMutableSet *words = [NSMutableSet setWithArray:[String(album).lowercaseString
        componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]];
    [words minusSet:[NSSet setWithArray:@[@"",@"a",@"the",@"of",@"and",@"music",@"from",@"film",
        @"version",@"deluxe",@"edition",@"japan",@"japanese",@"bonus",@"track",@"special",@"s"]]];
    return words;
}

// iTunes reports the same release at different UTC hours by storefront.
static BOOL SameDay(NSString *a, NSString *b) {
    if (!a.length || !b.length) return NO;
    if ([a isEqual:b]) return YES;
    return a.length >= 10 && b.length >= 10 && [a characterAtIndex:4] == '-' &&
        [a characterAtIndex:7] == '-' && [b hasPrefix:[a substringToIndex:10]];
}

static NSDictionary *Equivalent(NSDictionary *source, NSArray *tracks) {
    if (![source[@"ms"] longLongValue] || !source[@"date"] || !source[@"number"] || !source[@"disc"]) return nil;
    NSSet *words = AlbumWords(source[@"album"]);
    NSMutableDictionary *matches = [NSMutableDictionary new];
    for (NSDictionary *candidate in tracks) {
        if (![candidate[@"artistID"] isEqual:source[@"artistID"]] || !SameDay(candidate[@"date"],source[@"date"]) ||
            ![candidate[@"disc"] isEqual:source[@"disc"]] || ![candidate[@"number"] isEqual:source[@"number"]]) continue;
        long long delta = llabs([candidate[@"ms"] longLongValue] - [source[@"ms"] longLongValue]);
        if (delta > 350) continue;
        NSMutableSet *intersection = [AlbumWords(candidate[@"album"]) mutableCopy];
        [intersection intersectSet:words];
        if (!intersection.count && delta > 10) continue;
        if (!String(candidate[@"song"]).length) continue;
        matches[[candidate[@"song"] lowercaseString]] = candidate;
    }
    if (matches.count != 1) return nil;
    NSMutableDictionary *match = [matches.allValues.firstObject mutableCopy];
    // Keep the actual edition, including any Japan-only album suffix.
    match[@"album"] = source[@"album"];
    match[@"kind"] = @"song";
    return match;
}

static NSDictionary *Track(NSDictionary *item) {
    NSMutableDictionary *row = [NSMutableDictionary new];
    row[@"song"] = String(item[@"trackName"]);
    row[@"album"] = String(item[@"collectionName"]);
    row[@"artist"] = String(item[@"artistName"]);
    row[@"artistID"] = Number(item[@"artistId"]);
    row[@"ms"] = Number(item[@"trackTimeMillis"]);
    row[@"number"] = Number(item[@"trackNumber"]);
    row[@"disc"] = Number(item[@"discNumber"]);
    row[@"date"] = String(item[@"releaseDate"]).length ? item[@"releaseDate"] : nil;
    return row;
}

static void AppleLookup(NSString *country, NSArray *ids, CRReply reply) {
    // A single representative song gives localized names even when the
    // standalone artist/album entry is romanized in the same storefront.
    NSString *url = [NSString stringWithFormat:@"https://itunes.apple.com/lookup?id=%@&country=%@&entity=song&limit=1",
                      [ids componentsJoinedByString:@","], country];
    if ([country isEqual:@"discography"]) {
        url = [NSString stringWithFormat:@"https://itunes.apple.com/lookup?id=%@&country=us&entity=song&limit=200",ids.firstObject];
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    request.timeoutInterval = 10;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.HTTPCookieStorage = nil;
        c.URLCache = nil;
        session = [NSURLSession sessionWithConfiguration:c];
    });
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        NSArray *rows;
        if (!e && [(NSHTTPURLResponse *)r statusCode] == 200 && data.length && data.length < 4000000) {
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([obj isKindOfClass:NSDictionary.class] && [obj[@"results"] isKindOfClass:NSArray.class])
                rows = obj[@"results"];
        }
        reply(rows);
    }] resume];
}

@implementation CRCatalog {
    NSMutableDictionary<NSString *, NSDictionary *> *_records;
    NSMutableDictionary<NSString *, NSMutableOrderedSet *> *_pending;
    NSMutableSet *_busy;
    NSMutableDictionary *_retry;
    NSURL *_url;
    CRLookup _lookup;
    dispatch_queue_t _io;
    BOOL _scheduled, _dirty, _saving, _ready, _cacheOnly;
    NSMutableDictionary *_snapshot;
    NSMutableSet *_modified;
    NSMutableDictionary *_search;
    NSMutableDictionary<NSString *, NSMutableSet *> *_dependents;
    NSUInteger _active;
    NSTimeInterval _lastPrune;
}

- (instancetype)initWithCacheURL:(NSURL *)url lookup:(CRLookup)lookup {
    if (!(self = [super init])) return nil;
    _url = url;
    _lookup = lookup ? [lookup copy] : [^(NSString *c, NSArray *ids, CRReply reply) { AppleLookup(c,ids,reply); } copy];
    _preferences = @{};
    _snapshot = [NSMutableDictionary new];
    _search = [NSMutableDictionary new];
    _modified = [NSMutableSet new];
    _dependents = [NSMutableDictionary new];
    _records = [NSMutableDictionary new];
    _pending = [NSMutableDictionary new];
    _busy = [NSMutableSet new];
    _retry = [NSMutableDictionary new];
    _io = dispatch_queue_create("cn.xpwn.correct.files", DISPATCH_QUEUE_SERIAL);
    _ready = !url;
    if (url) dispatch_async(_io, ^{
        NSDictionary *saved = [NSDictionary dictionaryWithContentsOfURL:url];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (saved.count) {
                [saved enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *record, BOOL *stop) {
                    if (![record isKindOfClass:NSDictionary.class]) return;
                    NSMutableDictionary *copy = [record mutableCopy];
                    [copy addEntriesFromDictionary:self->_records[key] ?: @{}];
                    self->_records[key] = copy;
                    [self link:key toArtist:copy[@"jp"][@"artistID"]];
                }];
            }
            self->_ready = YES;
            [self prune];
            [self->_modified addObjectsFromArray:self->_records.allKeys];
            if (self.didChange) self.didChange();
        });
    });
    return self;
}

- (void)flush {
    if (!_url || !_dirty || !_ready) return;
    _dirty = NO;
    NSDictionary *snapshot = [_records copy];
    NSURL *url = _url;
    dispatch_async(_io, ^{
        [NSFileManager.defaultManager createDirectoryAtURL:url.URLByDeletingLastPathComponent
                              withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot
                                format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        [data writeToURL:url atomically:YES];
        [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    });
}

- (void)prune {
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    _lastPrune = now;
    for (NSString *key in _records.allKeys) {
        if (now - [_records[key][@"time"] doubleValue] < 14 * 86400) continue;
        NSString *parent = _records[key][@"jp"][@"artistID"];
        if (parent) [_dependents[parent] removeObject:key];
        [_dependents removeObjectForKey:key];
        [_records removeObjectForKey:key];
        [_snapshot removeObjectForKey:key];
        [_search removeObjectForKey:key];
        _dirty = YES;
    }
    if (_dirty) [self flush];
}

- (void)touch:(NSString *)key {
    NSDictionary *record = _records[key];
    if (!record) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now - [record[@"time"] doubleValue] < 1) return;
    NSMutableDictionary *updated = [record mutableCopy];
    updated[@"time"] = @(now);
    _records[key] = updated;
    [self saveSoon];
}

- (void)saveSoon {
    _dirty = YES;
    if (!_saving && _url) {
        _saving = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            self->_saving = NO;
            [self flush];
        });
    }
}

- (void)changed {
    [self saveSoon];
    if (_didChange) _didChange();
}

- (void)learnLanguage:(NSString *)language forID:(NSString *)identifier {
    if (!identifier.length || !language.length) return;
    NSString *lang = [language.lowercaseString componentsSeparatedByString:@"-"].firstObject;
    if ([_preferences[@"enabled"] isEqual:@NO]) return;
    if ([lang isEqual:@"und"] || [lang isEqual:@"mul"] || [_records[identifier][@"lang"] isEqual:lang]) return;
    NSMutableDictionary *rec = [_records[identifier] mutableCopy] ?: [NSMutableDictionary new];
    rec[@"lang"] = lang;
    rec[@"time"] = @(NSDate.date.timeIntervalSince1970);
    _records[identifier] = rec;
    [_modified addObject:identifier];
    [self changed];
}

- (void)link:(NSString *)key toArtist:(NSString *)artist {
    if (!artist || [key isEqual:artist]) return;
    if (!_dependents[artist]) _dependents[artist] = [NSMutableSet new];
    [_dependents[artist] addObject:key];
}

- (void)put:(NSDictionary *)row forID:(NSString *)identifier region:(NSString *)country {
    if (!identifier) return;
    NSMutableDictionary *rec = [_records[identifier] mutableCopy] ?: [NSMutableDictionary new];
    NSDictionary *existing = rec[country];
    if ([existing[@"sample"] boolValue] && ![row[@"sample"] boolValue]) return;
    rec[country] = row;
    if ([country isEqual:@"jp"]) [self link:identifier toArtist:row[@"artistID"]];
    if (_dependents[identifier]) [_modified unionSet:_dependents[identifier]];
    rec[@"time"] = @(NSDate.date.timeIntervalSince1970);
    _records[identifier] = rec;
    [_modified addObject:identifier];
}

- (void)ingest:(NSArray *)rows region:(NSString *)country ids:(NSArray *)ids {
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if ([country isEqual:@"discography"]) {
        NSString *artist = ids.firstObject;
        NSMutableArray *tracks = [NSMutableArray new];
        for (NSDictionary *item in rows) {
            if ([item isKindOfClass:NSDictionary.class] && [Number(item[@"artistId"]) isEqual:artist] &&
                [item[@"kind"] isEqual:@"song"]) [tracks addObject:Track(item)];
        }
        NSDictionary *value = tracks.count ? @{@"kind":@"discography", @"tracks":tracks} : @{@"until":@(now + 8*3600)};
        [self put:value forID:artist region:country];
        [self changed];
        return;
    }
    NSSet *wanted = [NSSet setWithArray:ids];
    NSMutableSet *found = [NSMutableSet new];
    for (NSDictionary *item in rows) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *song = Number(item[@"trackId"]), *album = Number(item[@"collectionId"]), *artist = Number(item[@"artistId"]);
        if (![wanted containsObject:song] && ![wanted containsObject:artist] && ![wanted containsObject:album]) continue;
        if (song && ![item[@"kind"] isEqual:@"song"]) continue;
        NSString *performer = String(item[@"artistName"]);
        NSMutableDictionary *row = [@{@"genre":String(item[@"primaryGenreName"]), @"artist":performer,
            @"sample":@(song != nil)} mutableCopy];
        if (song) [row addEntriesFromDictionary:Track(item)];
        if (album) row[@"album"] = String(item[@"collectionName"]);
        if (artist) row[@"artistID"] = artist;
        if (album) row[@"albumID"] = album;
        for (NSString *kind in @[@"song",@"album",@"artist"]) {
            NSString *key = [kind isEqual:@"song"] ? song : ([kind isEqual:@"album"] ? album : artist);
            if (!key || ![String(row[kind]) length]) continue;
            if ([kind isEqual:@"artist"] && CRHasCollaboration(performer) && song) continue;
            NSMutableDictionary *entry = [row mutableCopy];
            entry[@"kind"] = kind;
            [self put:entry forID:key region:country];
            [found addObject:key];
        }
    }
    for (NSString *key in ids) {
        if ([found containsObject:key]) continue;
        if (_records[key][country][@"kind"]) {
            _retry[[country stringByAppendingString:key]] = @(now + 3600);
        } else {
            [self put:@{@"until":@(now + 8*3600)} forID:key region:country];
        }
    }
    [self changed];
}

- (void)pump {
    _scheduled = NO;
    if (_active >= 2) return;
    for (NSString *country in _pending.allKeys) {
        NSMutableOrderedSet *queue = _pending[country];
        if (!queue.count) continue;
        NSRange range = NSMakeRange(0, [country isEqual:@"discography"] ? 1 : MIN(queue.count, 35));
        NSMutableArray *ids = [NSMutableArray new];
        for (NSString *key in [queue.array subarrayWithRange:range]) {
            if (_records[key][country][@"kind"]) [_busy removeObject:[country stringByAppendingString:key]];
            else [ids addObject:key];
        }
        [queue removeObjectsInRange:range];
        if (!ids.count) { if (queue.count) [self schedule]; continue; }
        _requestCount++;
        _active++;
        _lookup(country, ids, ^(NSArray *rows) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_active--;
                for (NSString *identifier in ids) {
                    NSString *key = [country stringByAppendingString:identifier];
                    [self->_busy removeObject:key];
                    if (!rows) self->_retry[key] = @(NSDate.date.timeIntervalSince1970 + 90);
                    else [self->_retry removeObjectForKey:key];
                }
                if (rows) [self ingest:rows region:country ids:ids];
                [self schedule];
            });
        });
        if (_active == 2) break;
    }
}

- (void)schedule {
    if (_scheduled || _active >= 2) return;
    BOOL hasWork = NO;
    for (NSOrderedSet *q in _pending.allValues) if (q.count) { hasWork = YES; break; }
    if (!hasWork) return;
    _scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self pump]; });
}

- (NSDictionary *)fetch:(NSString *)country identifier:(NSString *)identifier {
    NSDictionary *row = _records[identifier][country];
    double now = NSDate.date.timeIntervalSince1970;
    if (_cacheOnly || row[@"kind"] || [row[@"until"] doubleValue] > now) return row;
    NSString *key = [country stringByAppendingString:identifier];
    if ([_retry[key] doubleValue] <= now && ![_busy containsObject:key]) {
        [_busy addObject:key];
        if (!_pending[country]) _pending[country] = [NSMutableOrderedSet new];
        [_pending[country] addObject:identifier];
        [self schedule];
    }
    return row;
}

- (void)recordUse:(NSString *)identifier {
    if (!_ready || !identifier.length) return;
    if (NSDate.date.timeIntervalSince1970 - _lastPrune > 3600) [self prune];
    [self touch:identifier];
    NSDictionary *related = _records[identifier][@"jp"] ?: _records[identifier][@"us"];
    if (related[@"artistID"]) [self touch:related[@"artistID"]];
    if (related[@"albumID"]) [self touch:related[@"albumID"]];
}

- (NSDictionary *)namesForID:(NSString *)identifier kind:(NSString *)kind {
    if ([_preferences[@"song"] isEqual:@NO] && [_preferences[@"album"] isEqual:@NO] &&
        [_preferences[@"artist"] isEqual:@NO]) return @{};
    if (!_ready || !identifier.length || identifier.length > 18 || !identifier.longLongValue ||
        ![[NSString stringWithFormat:@"%lld", identifier.longLongValue] isEqual:identifier] ||
        identifier.longLongValue < 0 || [_preferences[@"enabled"] isEqual:@NO]) return nil;
    if (!_cacheOnly) [self recordUse:identifier];
    NSDictionary *record = _records[identifier];
    NSDictionary *jp = [self fetch:@"jp" identifier:identifier];
    if (!jp) return nil;
    NSString *lang = Language(record);
    // Consult the US spelling only for uncertain Japanese localizations.
    NSString *genre = String(jp[@"genre"]);
    if (!record[@"lang"] && ([lang isEqual:@"en"] || (![genre containsString:@"J-Pop"] &&
        [lang isEqual:@"ja"] && !Has(String(jp[@"song"]), @"[ぁ-ゖ]") && !Has(genre, @"アニメ|演歌")))) {
        if (![self fetch:@"us" identifier:identifier]) return nil;
        lang = Language(record);
    }
    NSArray *order = CROrder(lang,_preferences[lang]);
    NSDictionary *row = nil;
    NSString *target = nil;
    BOOL englishFallback = NO;
    for (NSString *country in order) {
        if ([country isEqual:@"original"]) break;
        if ([country isEqual:@"us"]) englishFallback = YES;
        NSDictionary *candidate = [self fetch:country identifier:identifier];
        if (!candidate) return nil;
        if ([candidate[@"kind"] isEqual:kind] && String(candidate[kind]).length) {
            target = country;
            row = candidate;
            break;
        }
        // A Japan-only song ID can be absent in the US. A confirmed match
        // in the artist's cached US catalog outranks lower-priority regions.
        if ([country isEqual:@"us"] && [lang isEqual:@"en"] && [kind isEqual:@"song"] &&
            jp[@"artistID"] && Has(String(jp[@"song"]), @"[ァ-ヿ]")) {
            row = Equivalent(jp,_records[jp[@"artistID"]][@"discography"][@"tracks"]);
            if (row) { target = country; break; }
        }
    }
    BOOL chinese = [@[@"zh",@"yue"] containsObject:lang] && target && [@[@"cn",@"tw",@"hk"] containsObject:target];
    if (!row && englishFallback && [lang isEqual:@"en"] && jp[@"kind"]) {
        target = @"us";
        NSString *artistID = jp[@"artistID"];
        NSDictionary *artist = artistID ? _records[artistID][@"us"] : nil;
        if ([kind isEqual:@"song"] && artistID && Has(String(jp[@"song"]), @"[ァ-ヿ]")) {
            if (!jp[@"ms"] && record[@"jp-en"] && !_cacheOnly) {
                // Older local cache entries predate edition matching.
                NSMutableDictionary *upgraded = [record mutableCopy];
                [upgraded removeObjectForKey:@"jp"];
                [upgraded removeObjectForKey:@"jp-en"];
                _records[identifier] = upgraded;
                [self fetch:@"jp" identifier:identifier];
                return nil;
            }
            NSDictionary *index = [self fetch:@"discography" identifier:artistID];
            NSDictionary *same = Equivalent(jp,index[@"tracks"]);
            if (same) row = same;
        }
        if (!artist[@"artist"] && artistID && ![kind isEqual:@"artist"]) artist = [self fetch:@"us" identifier:artistID];
        if (!row[@"kind"] && artist[@"artist"] && ![_preferences[@"artist"] isEqual:@NO])
            return @{@"artist":artist[@"artist"]};
    }
    if (![row[@"kind"] isEqual:kind]) return @{};
    NSMutableDictionary *names = [NSMutableDictionary new];
    for (NSString *field in @[@"song",@"artist",@"album"]) {
        if ([_preferences[field] isEqual:@NO]) continue;
        if ([kind isEqual:@"artist"] && ![field isEqual:@"artist"]) continue;
        if ([kind isEqual:@"album"] && [field isEqual:@"song"]) continue;
        NSString *value = String(row[field]);
        if (value.length) names[field] = chinese ? Chinese(value, target) : value;
    }
    // The same artist ID can appear in hundreds of recordings. Resolve
    // it once per storefront without discarding multi-artist credits.
    if (row[@"artistID"] && names[@"artist"] && !CRHasCollaboration(names[@"artist"])) {
        NSString *shared = _records[row[@"artistID"]][target][@"artist"];
        if (shared.length && !CRHasCollaboration(shared)) names[@"artist"] = chinese ? Chinese(shared,target) : shared;
    }
    return names;
}

- (void)setPreferences:(NSDictionary *)prefs {
    _preferences = [prefs copy];
    [_modified addObjectsFromArray:_records.allKeys];
}

- (NSDictionary *)searchIndex { return [_search copy]; }

- (void)indexRecord:(NSDictionary *)record key:(NSString *)key {
    NSMutableSet *names = [NSMutableSet new];
    for (NSString *region in @[@"jp",@"us",@"cn",@"hk",@"tw",@"kr"]) {
        NSDictionary *row = record[region];
        for (NSString *field in @[@"song",@"artist",@"album"]) {
            if (String(row[field]).length) [names addObject:row[field]];
        }
    }
    for (NSString *field in @[@"song",@"album",@"artist"]) {
        if (_snapshot[key][field]) [names addObject:_snapshot[key][field]];
    }
    _search[key] = CRFold([names.allObjects componentsJoinedByString:@"|"]);
}

- (CRNames *)displayNames {
    return [[CRNames alloc] initWithRecords:_records display:_snapshot preferences:_preferences];
}

- (NSSet *)originalNames {
    NSMutableSet *terms = [NSMutableSet new];
    for (NSDictionary *record in _records.allValues) {
        NSDictionary *source = record[@"jp"];
        NSString *kind = source[@"kind"];
        if (kind && String(source[kind]).length) [terms addObject:[source[kind] lowercaseString]];
    }
    return terms;
}

- (NSDictionary *)searchAliases {
    if ([_preferences[@"enabled"] isEqual:@NO]) return @{};
    NSMutableDictionary *aliases = [NSMutableDictionary new];
    for (NSString *key in _snapshot) {
        NSDictionary *record = _records[key];
        NSString *field = record[@"jp"][@"kind"];
        if (!field) continue;
        NSString *display = _snapshot[key][field];
        if (!display.length) continue;
        NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSetWithObject:display];
        for (NSString *region in @[@"jp",@"us",@"cn",@"hk",@"tw",@"kr"]) {
            NSString *name = record[region][field];
            if (name.length) [names addObject:name];
        }
        if (names.count < 2) continue;
        for (NSString *name in names) {
            NSMutableArray *others = [names.array mutableCopy];
            [others removeObject:name];
            aliases[name.lowercaseString] = others;
        }
    }
    return aliases;
}

// Snapshot dictionaries are replaced, never edited in place. Fold the search
// index and resolve changed records off the UI thread. Callers serialize builds.
- (void)buildDisplayWithCompletion:(void (^)(NSDictionary *, CRNames *, NSDictionary *, NSSet *, NSDictionary *))completion {
    CRCatalog *worker = [[CRCatalog alloc] initWithCacheURL:nil lookup:nil];
    worker->_records = [_records mutableCopy];
    worker->_preferences = _preferences;
    worker->_snapshot = [_snapshot mutableCopy];
    worker->_search = [_search mutableCopy];
    worker->_modified = [_modified mutableCopy];
    [_modified removeAllObjects];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *names = [worker displaySnapshot];
        CRNames *labels = [worker displayNames];
        NSDictionary *aliases = [worker searchAliases];
        NSSet *terms = [worker originalNames];
        NSDictionary *index = [worker searchIndex];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_snapshot = worker->_snapshot;
            self->_search = worker->_search;
            completion(names,labels,aliases,terms,index);
        });
    });
}

- (NSDictionary *)displaySnapshot {
    // Resolve against one consistent set of records and preferences.
    _cacheOnly = YES;
    for (NSString *key in _modified) {
        NSDictionary *record = _records[key];
        NSString *kind = record[@"jp"][@"kind"] ?: record[@"us"][@"kind"] ?: record[@"hk"][@"kind"];
        NSDictionary *names = kind ? [self namesForID:key kind:kind] : nil;
        if (names.count) {
            NSMutableDictionary *copy = [names mutableCopy];
            copy[@"kind"] = kind;
            _snapshot[key] = copy;
        }
        else [_snapshot removeObjectForKey:key];
        if ([kind isEqual:@"song"]) [self indexRecord:record key:key];
    }
    _cacheOnly = NO;
    [_modified removeAllObjects];
    return [_snapshot copy];
}
@end
