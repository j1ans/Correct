#import <Foundation/Foundation.h>

static inline NSArray<NSString *> *CRSearchVariants(NSString *query, NSDictionary<NSString *, NSArray *> *aliases) {
    if (!query.length || query.length > 180) return @[];
    NSMutableOrderedSet *variants = [NSMutableOrderedSet orderedSetWithObject:query];
    for (int reverse = 0; reverse <= 1; reverse++) {
        NSMutableString *candidate = [query mutableCopy];
        CFStringTransform((__bridge CFMutableStringRef)candidate, NULL, CFSTR("Traditional-Simplified"), reverse);
        [variants addObject:candidate];
    }
    for (NSString *key in variants.array) {
        for (NSString *alias in aliases[key.lowercaseString]) {
            if (alias.length) [variants addObject:alias];
            if (variants.count >= 5) break;
        }
        if (variants.count >= 5) break;
    }
    [variants removeObject:query];
    return variants.array;
}

// The original spellings in the local catalog are independent of the names
// displayed by Correct. Respect a literal match before substituting an alias.
static inline NSString *CRLibraryTerm(NSString *query, NSDictionary *aliases, NSSet<NSString *> *terms) {
    if (!query.length || query.length > 180 || [terms containsObject:query.lowercaseString]) return query;
    NSArray *variants = CRSearchVariants(query,aliases);
    if (!variants.count) return query;
    for (NSString *variant in variants)
        if ([terms containsObject:variant.lowercaseString]) return variant;
    NSString *best;
    NSString *lower = query.lowercaseString;
    for (NSString *term in terms) {
        if ([term containsString:lower]) return query;
        if (best) continue;
        for (NSString *variant in variants) {
            if ([term containsString:variant.lowercaseString]) { best = variant; break; }
        }
    }
    return best ?: query;
}

static inline NSString *CRFold(NSString *value) {
    if (!value.length) return @"";
    NSMutableString *text = [value.lowercaseString mutableCopy];
    if ([text rangeOfString:@"[一-鿿]" options:NSRegularExpressionSearch].location != NSNotFound)
        CFStringTransform((__bridge CFMutableStringRef)text, NULL, CFSTR("Traditional-Simplified"), NO);
    return [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            componentsJoinedByString:@""];
}
