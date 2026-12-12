#import <Foundation/Foundation.h>
#import "CRNames.h"

FOUNDATION_EXPORT NSString *CRLyricLanguage(NSString *ttml);

typedef void (^CRReply)(NSArray<NSDictionary *> *rows);
typedef void (^CRLookup)(NSString *region, NSArray<NSString *> *ids, CRReply reply);

// Reads and scheduling run on the main queue. Transport and disk I/O are asynchronous.
@interface CRCatalog : NSObject
@property (nonatomic, copy) void (^didChange)(void);
@property (nonatomic, copy) NSDictionary *preferences;
@property (nonatomic, readonly) NSUInteger requestCount;
- (instancetype)initWithCacheURL:(NSURL *)url lookup:(CRLookup)lookup;
- (NSDictionary *)namesForID:(NSString *)identifier kind:(NSString *)kind;
- (void)learnLanguage:(NSString *)language forID:(NSString *)identifier;
- (void)recordUse:(NSString *)identifier;
- (void)flush;
- (NSDictionary *)displaySnapshot;
- (void)buildDisplayWithCompletion:(void (^)(NSDictionary *names, CRNames *labels,
    NSDictionary *aliases, NSSet *terms, NSDictionary *index))completion;
- (NSDictionary *)searchAliases;
- (NSSet *)originalNames;
- (NSDictionary *)searchIndex;
- (CRNames *)displayNames;
@property (nonatomic, readonly) BOOL ready;
@end
