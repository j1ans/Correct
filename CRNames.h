#import <Foundation/Foundation.h>

// Immutable once published. One instance serves models, reusable rows and
// player/header labels for a single set of catalog and preference values.
@interface CRNames : NSObject
- (instancetype)initWithRecords:(NSDictionary *)records display:(NSDictionary *)display preferences:(NSDictionary *)preferences;
- (NSString *)identifierFor:(NSString *)raw field:(NSString *)field;
- (NSString *)text:(NSString *)raw field:(NSString *)field candidate:(NSString *)candidate;
- (NSString *)header:(NSString *)raw;
@end

FOUNDATION_EXPORT BOOL CRHasCollaboration(NSString *name);
