#import "../CRCatalog.h"
#import "../CRRegions.h"
#import "../CRSearch.h"

static void Spin(double seconds) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void Until(BOOL (^done)(void)) {
    for (int i=0;i<150 && !done();i++) Spin(0.02);
    NSCAssert(done(),@"timed out");
}
static NSDictionary *Song(int sid, int artist, NSString *name, NSString *person, NSString *genre) {
    return @{@"kind":@"song", @"trackId":@(sid), @"artistId":@(artist), @"collectionId":@(sid+1000),
        @"trackName":name, @"artistName":person, @"collectionName":@"Example Edition",
        @"primaryGenreName":genre, @"trackNumber":@3, @"discNumber":@1,
        @"trackTimeMillis":@236033,@"releaseDate":@"2013-01-01"};
}
static void TestLyricLanguage(void) {
    NSString *japanese = @"<tt xml:lang='en'><body><div>"
        "<p>あいうえお</p><p><span>かき</span><span>くけこ</span></p><p>さしすせそ</p><p>ABC</p>"
        "</div></body></tt>";
    NSCAssert([CRLyricLanguage(japanese) isEqual:@"ja"],@"Japanese lead with English tag");
    NSString *translated = @"<tt xml:lang='en-US' xmlns:ttm='urn:example'>"
        "<head><metadata><translation><p>あいうえお</p><p>あいうえお</p><p>あいうえお</p></translation></metadata></head>"
        "<body><p>A<span ttm:role='x-translation'>あいうえお</span></p>"
        "<p>B<span ttm:role='x-bg'>かきくけこ</span></p><p>C<span ttm:role='x-roman'>さしすせそ</span></p>"
        "<p>あいうえお</p></body></tt>";
    NSCAssert([CRLyricLanguage(translated) isEqual:@"en"],@"ignore translations and isolated Japanese");
    NSCAssert([CRLyricLanguage(@"<tt xml:lang='zh-Hant'><body/></tt>") isEqual:@"zh"],@"preserve other languages");
    NSCAssert(!CRLyricLanguage(@"<tt xml:lang='en'><body>"),@"malformed response");
    CRCatalog *store = [[CRCatalog alloc] initWithCacheURL:nil lookup:^(NSString *region,NSArray *ids,CRReply reply) {
        if ([region isEqual:@"jp"]) reply(@[Song(11,211,@"空は高く風は歌う",@"春奈るな",@"アニメ"),
                                             Song(12,212,@"ブルー",@"シンガー",@"アニメ")]);
        else if ([region isEqual:@"us"]) reply(@[Song(11,211,@"Soraha Takaku Kazeha Utau",@"Luna Haruna",@"Anime"),
                                                 Song(12,212,@"Blue",@"Singer",@"Anime")]);
        else NSCAssert(NO,@"unexpected source");
    }];
    [store learnLanguage:@"en" forID:@"11"];
    [store learnLanguage:@"en" forID:@"12"];
    Until(^BOOL{
        [store namesForID:@"11" kind:@"song"];
        return [store namesForID:@"12" kind:@"song"] != nil;
    });
    NSDictionary *names = [store displaySnapshot];
    NSCAssert([names[@"11"][@"song"] isEqual:@"空は高く風は歌う"] &&
              [names[@"11"][@"artist"] isEqual:@"春奈るな"],@"correct the old en cache");
    NSCAssert([names[@"12"][@"song"] isEqual:@"Blue"],@"anime genre alone is not enough");
    store.preferences=@{@"ja":@[@"us",@"original"]};
    Until(^BOOL{ return [store namesForID:@"11" kind:@"song"] != nil; });
    NSCAssert([[store displaySnapshot][@"11"][@"song"] isEqual:@"Soraha Takaku Kazeha Utau"],@"respect source order");
}

static void TestCollaboration(void) {
    NSDictionary *records = @{
        @"1":@{@"jp":@{@"kind":@"song", @"song":@"テスト (feat. ミーゴス)",@"artist":@"ケイティ・ペリー"}},
        @"2":@{@"jp":@{@"kind":@"artist",@"artist":@"ケイティ・ペリー"}},
        @"3":@{@"jp":@{@"kind":@"song",@"song":@"Lies (feat. Lana Del Rey)",@"artist":@"Zach Bryan & ラナ・デル・レイ"}},
        @"4":@{@"jp":@{@"kind":@"album",@"album":@"テスト盤"}},
        @"5":@{@"jp":@{@"kind":@"song",@"song":@"同じ"}},
        @"6":@{@"jp":@{@"kind":@"song",@"song":@"同じ"}},
    };
    NSDictionary *display = @{
        @"1":@{@"song":@"Test (feat. Migos)",@"artist":@"Katy Perry"},
        @"2":@{@"artist":@"Katy Perry"},
        @"3":@{@"song":@"Lies (feat. Lana Del Rey)",@"artist":@"Zach Bryan & Lana Del Rey"},
        @"4":@{@"album":@"Test Edition"},
        @"5":@{@"song":@"Same"},@"6":@{@"song":@"Different"}
    };
    CRNames *names = [[CRNames alloc] initWithRecords:records display:display preferences:@{}];
    NSCAssert([[names header:@"テスト (feat. ミーゴス)"] isEqual:@"Test (feat. Migos)"],@"song header");
    NSCAssert([[names header:@"ケイティ・ペリー feat. ミーゴス"] isEqual:@"Katy Perry feat. Migos"],@"credit from a title");
    NSCAssert([[names header:@"Zach Bryan & ラナ・デル・レイ · 2025"] isEqual:@"Zach Bryan & Lana Del Rey · 2025"],@"joint credit");
    NSCAssert([[names header:@"ケイティ・ペリー · テスト盤"] isEqual:@"Katy Perry · Test Edition"],@"album line");
    NSCAssert([[names text:@"ケイティ・ペリー & Unknown" field:@"artist" candidate:@"Katy Perry"] isEqual:@"Katy Perry & Unknown"],@"keep missing guest");
    NSCAssert([[names text:@"Test [FT. ミーゴス] [Live]" field:@"song" candidate:nil] isEqual:@"Test [FT. Migos] [Live]"],@"ft and version");
    NSCAssert([[names text:@"Test（featuring ミーゴス）" field:@"song" candidate:nil] isEqual:@"Test（featuring Migos）"],@"alternate brackets");
    NSCAssert([[names text:@"Test (feat. ミーゴス & C&K)" field:@"song" candidate:@"Test (feat. Migos)"] isEqual:@"Test (feat. Migos & C&K)"],@"partial lineup");
    NSCAssert([[names text:@"テスト (feat. ミーゴス)" field:@"song" candidate:@"Test"] isEqual:@"Test (feat. Migos)"],@"preserve omitted guest");
    NSCAssert([[names header:@"同じ"] isEqual:@"同じ"] && ![names identifierFor:@"同じ" field:@"song"],@"ambiguous title");
    NSCAssert([[names text:@"同じ" field:@"song" candidate:@"Different"] isEqual:@"Different"],@"recording ID wins");
    NSCAssert([[names header:@"ケイティ・ペリー、ミーゴス & Nobody"] isEqual:@"Katy Perry、Migos & Nobody"],@"mixed separators");
    NSCAssert([[names header:@"Artist ft. ミーゴス"] isEqual:@"Artist ft. Migos"],@"artist abbreviation");
    NSCAssert([[names header:@"C&K"] isEqual:@"C&K"],@"band name");
    CRNames *off = [[CRNames alloc] initWithRecords:records display:display preferences:@{@"enabled":@NO}];
    NSCAssert([[off header:@"ケイティ・ペリー feat. ミーゴス"] isEqual:@"ケイティ・ペリー feat. ミーゴス"],@"disabled");
    CRNames *noSong = [[CRNames alloc] initWithRecords:records display:display preferences:@{@"song":@NO}];
    NSCAssert([[noSong text:@"テスト (feat. ミーゴス)" field:@"song" candidate:@"Test"] isEqual:@"テスト (feat. ミーゴス)"],@"song switch");
    CRNames *noArtist = [[CRNames alloc] initWithRecords:records display:display preferences:@{@"artist":@NO}];
    NSCAssert([[noArtist header:@"ケイティ・ペリー feat. ミーゴス"] isEqual:@"ケイティ・ペリー feat. ミーゴス"],@"artist switch");
}

static void TestRegionalGuest(void) {
    // One recording can use a different ID and UTC hour in each country.
    // A similarly named track released a day later must not count as a hit.
    CRCatalog *store = [[CRCatalog alloc] initWithCacheURL:nil lookup:^(NSString *region, NSArray *ids, CRReply reply) {
        if ([region isEqual:@"jp"]) {
            NSMutableDictionary *local = [Song(45,212,@"Bon Appétit (feat. ミーゴス)",@"ケイティ・ペリー",@"ポップ") mutableCopy];
            local[@"releaseDate"] = @"2017-04-28T12:00:00Z";
            reply(@[local]);
        } else if ([region isEqual:@"discography"]) {
            NSMutableDictionary *us = [Song(46,212,@"Bon Appétit (feat. Migos)",@"Katy Perry",@"Pop") mutableCopy];
            us[@"releaseDate"] = @"2017-04-28T07:00:00Z";
            NSMutableDictionary *different = [us mutableCopy];
            different[@"releaseDate"] = @"2017-04-29T07:00:00Z";
            different[@"trackName"] = @"Wrong Song";
            reply(@[different,us]);
        } else reply(@[]);
    }];
    Until(^BOOL{
        return [[store namesForID:@"45" kind:@"song"][@"song"] isEqual:@"Bon Appétit (feat. Migos)"];
    });
    NSUInteger count = store.requestCount;
    store.preferences = @{@"en":@[@"us",@"hk",@"cn",@"original"]};
    NSDictionary *display = [store displaySnapshot];
    NSCAssert([display[@"45"][@"artist"] isEqual:@"Katy Perry"],@"use cached preferred edition");
    NSCAssert([[[store displayNames] header:@"ケイティ・ペリー feat. ミーゴス"] isEqual:@"Katy Perry feat. Migos"],@"reuse credit");
    NSCAssert(store.requestCount == count,@"alias lookup used network");
}

static void TestSearch(void) {
    NSSet *terms=[NSSet setWithObjects:@"鄧麗欣",@"電燈膽",@"台北",@"東京事変",nil];
    NSCAssert([CRLibraryTerm(@"邓",@{},terms) isEqual:@"鄧"],@"one character");
    NSCAssert([CRFold(@"电灯胆") isEqual:CRFold(@"電燈膽")],@"simplified");
    NSCAssert([CRLibraryTerm(@"台北",@{},terms) isEqual:@"台北"],@"literal");
    NSCAssert([CRLibraryTerm(@"Tokyo Incidents",@{@"tokyo incidents":@[@"東京事変"]},terms) isEqual:@"東京事変"],@"alias");
    NSArray *ko=CROrder(@"ko",nil);
    NSCAssert([ko[0] isEqual:@"cn"] && [ko[1] isEqual:@"kr"],@"Korean priority");
    NSArray *yue=CROrder(@"yue",nil);
    NSCAssert([yue[0] isEqual:@"hk"] && [yue[1] isEqual:@"cn"] && [yue[2] isEqual:@"tw"],@"HK priority");
    NSArray *sorted=CROrder(@"yue",@[@"tw",@"tw",@"original",@"unused"]);
    NSCAssert(sorted.count==7 && [sorted[1] isEqual:@"original"],@"unique preference order");
}

static void TestRequests(NSURL *url) {
    __block NSMutableDictionary *calls=[NSMutableDictionary new];
    CRLookup lookup=^(NSString *region, NSArray *ids, CRReply reply) {
        calls[region]=@([calls[region] integerValue]+1);
        NSCAssert([NSSet setWithArray:ids].count==ids.count && ids.count<=35,@"duplicate/oversized batch");
        NSMutableArray *rows=[NSMutableArray new];
        for(NSString *key in ids) {
            int n=key.intValue;
            if ([region isEqual:@"jp"]) {
                if (n==1) [rows addObject:Song(1,201,@"朝の光",@"日本の歌手",@"J-Pop")];
                if (n==2) [rows addObject:Song(2,202,@"電燈膽",@"鄧麗欣",@"広東ポップ")];
                if (n==3) [rows addObject:Song(3,203,@"歌",@"歌手",@"K-Pop")];
                if (n==4 || n==5) [rows addObject:Song(n,204,@"ヤング",@"ラナ",@"ポップ")];
            }
            if ([region isEqual:@"hk"] && n==2) [rows addObject:Song(2,202,@"電燈膽",@"鄧麗欣",@"Cantopop")];
            if ([region isEqual:@"cn"] && n==2) [rows addObject:Song(2,202,@"电灯胆",@"邓丽欣",@"粤语流行")];
            if ([region isEqual:@"kr"] && n==3) [rows addObject:Song(3,203,@"노래",@"가수",@"K-Pop")];
            if ([region isEqual:@"discography"] && n==204)
                [rows addObject:Song(14,204,@"Young and Beautiful",@"Lana Del Rey",@"Pop")];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,50*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ reply(rows); });
    };
    CRCatalog *store = [[CRCatalog alloc] initWithCacheURL:url lookup:lookup];
    Until(^BOOL{ return store.ready; });
    void (^request)(void)=^{
        for (int i=1;i<=5;i++) [store namesForID:@(i).stringValue kind:@"song"];
    };
    for(int i=0;i<60;i++) request();
    Spin(0.2);
    request();
    Until(^BOOL{
        request();
        return [[store namesForID:@"4" kind:@"song"][@"song"] isEqual:@"Young and Beautiful"] &&
               [[store namesForID:@"3" kind:@"song"][@"song"] isEqual:@"노래"];
    });
    NSCAssert([calls[@"jp"] intValue]==1 && [calls[@"discography"] intValue]==1,@"failed to coalesce artist or region");
    NSCAssert([[store namesForID:@"2" kind:@"song"][@"song"] isEqual:@"電燈膽"],@"HK default");
    NSCAssert([[store namesForID:@"202" kind:@"artist"][@"artist"] isEqual:@"鄧麗欣"],@"artist reuse");
    NSCAssert([[store namesForID:@"1002" kind:@"album"][@"album"] isEqual:@"Example Edition"],@"album reuse");
    NSDictionary *stable=[store displaySnapshot];
    store.preferences=@{@"yue":@[@"cn",@"hk",@"original"], @"artist":@NO};
    Until(^BOOL{ return [[store namesForID:@"2" kind:@"song"][@"song"] isEqual:@"电灯胆"]; });
    NSCAssert([stable[@"2"][@"song"] isEqual:@"電燈膽"] && ![store displaySnapshot][@"2"][@"artist"],@"snapshot or field switch");
    store.preferences=@{@"enabled":@NO};
    NSCAssert(![store displaySnapshot].count,@"disabled");
    store.preferences=@{};
    request();
    NSUInteger count=store.requestCount;
    for(int i=0;i<10;i++) request();
    Spin(0.35);
    NSCAssert(store.requestCount==count,@"warm scroll fetched again");
    [store flush];
    Until(^BOOL{ return [NSDictionary dictionaryWithContentsOfURL:url].count>0; });
    NSLog(@"5 songs, %lu batches, no extra requests on repeated reads",(unsigned long)count);
}

// Simulate one page that stays open while a batch completes. Capture a
// preference change during an in-flight build and verify the next display.
static void TestLiveUpdates(void) {
    __block CRReply response = nil;
    CRCatalog *store = [[CRCatalog alloc] initWithCacheURL:nil lookup:^(NSString *region, NSArray *ids, CRReply reply) {
        NSCAssert([region isEqual:@"jp"] && [ids isEqual:@[@"7"]],@"unexpected initial request");
        response = [reply copy];
    }];
    NSCAssert(![store namesForID:@"7" kind:@"song"],@"cold request should keep original text");
    Until(^BOOL{ return response != nil; });
    __block BOOL applied = NO;
    __weak CRCatalog *weakStore = store;
    store.didChange = ^{
        CRCatalog *current = weakStore;
        [current buildDisplayWithCompletion:^(NSDictionary *names, CRNames *headers, NSDictionary *aliases,
                                              NSSet *terms, NSDictionary *index) {
            NSCAssert(NSThread.isMainThread,@"visible names must be delivered on the main thread");
            NSCAssert([names[@"7"][@"song"] isEqual:@"ひかり"] &&
                      [[headers identifierFor:@"歌手" field:@"artist"] isEqual:@"207"] && [index[@"7"] containsString:@"歌手"],
                      @"live display, header and search must agree");
            [current buildDisplayWithCompletion:^(NSDictionary *next, CRNames *updatedHeaders,
                                                   NSDictionary *otherAliases, NSSet *otherTerms, NSDictionary *otherIndex) {
                NSCAssert([next[@"7"][@"song"] isEqual:@"ひかり"] && !next[@"7"][@"artist"] &&
                          [[updatedHeaders text:@"歌手" field:@"artist" candidate:@"changed"] isEqual:@"歌手"],@"new preferences lost during background build");
                applied = YES;
            }];
        }];
        current.preferences = @{@"artist":@NO};
    };
    response(@[Song(7,207,@"ひかり",@"歌手",@"J-Pop")]);
    response = nil;
    Until(^BOOL{ return applied; });
    NSCAssert(store.requestCount == 1,@"refresh sent additional requests");
}

static void TestExpiry(NSURL *url) {
    NSMutableDictionary *file=[[NSDictionary dictionaryWithContentsOfURL:url] mutableCopy];
    double now=NSDate.date.timeIntervalSince1970;
    for (NSString *key in @[@"1",@"2",@"202",@"1002"]) {
        NSMutableDictionary *entry=[file[key] mutableCopy];
        entry[@"time"]=@(now-([key isEqual:@"1"] ? 15 : 13)*86400);
        file[key]=entry;
    }
    [file writeToURL:url atomically:YES];
    CRCatalog *store=[[CRCatalog alloc] initWithCacheURL:url lookup:^(NSString *r,NSArray *ids,CRReply reply){
        NSCAssert(NO,@"relaunch used network");
    }];
    Until(^BOOL{ return store.ready; });
    NSCAssert(![store displaySnapshot][@"1"] && [store displaySnapshot][@"2"],@"14 day idle pruning");
    [store namesForID:@"2" kind:@"song"];
    [store flush];
    Until(^BOOL{return [[NSDictionary dictionaryWithContentsOfURL:url][@"2"][@"time"] doubleValue]>=now;});
    NSDictionary *newFile=[NSDictionary dictionaryWithContentsOfURL:url];
    NSCAssert([newFile[@"202"][@"time"] doubleValue]>=now && [newFile[@"1002"][@"time"] doubleValue]>=now,@"missing related touch");
    Spin(0.25);
}
int main(void) {
    @autoreleasepool {
        NSURL *folder=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        NSURL *url=[folder URLByAppendingPathComponent:@"test.plist"];
        TestSearch();
        TestCollaboration();
        TestRegionalGuest();
        TestLyricLanguage();
        TestLiveUpdates();
        TestRequests(url);
        TestExpiry(url);
        [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
        puts("Correct tests passed.");
    }
}
