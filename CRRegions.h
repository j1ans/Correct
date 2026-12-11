#import <Foundation/Foundation.h>

// "original" ends the lookup chain. Items below it are available to drag
// into the active group without adding extra requests by default.
static inline NSArray<NSString *> *CROrder(NSString *language, id preference) {
    NSDictionary *defaults = @{@"ja":@"jp", @"en":@"us,hk", @"ko":@"cn,kr",
        @"zh":@"cn,tw,hk", @"yue":@"hk,cn,tw", @"other":@"original"};
    NSArray *all = @[@"original",@"jp",@"us",@"hk",@"cn",@"tw",@"kr"];
    NSMutableOrderedSet *result = [NSMutableOrderedSet new];
    if ([preference isKindOfClass:NSArray.class]) {
        for (id key in preference) if ([all containsObject:key]) [result addObject:key];
    } else if ([all containsObject:preference]) {
        [result addObject:preference];
    }
    NSString *fallback = defaults[language] ?: @"original";
    [result addObjectsFromArray:[fallback componentsSeparatedByString:@","]];
    [result addObjectsFromArray:all];
    return result.array;
}
