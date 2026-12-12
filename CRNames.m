#import "CRNames.h"

static NSRegularExpression *Separator(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
            @"(?:\\s+(?:&|＆|×|x|feat(?:uring)?\\.?|ft\\.?)\\s+|,\\s+|[、，]\\s*)"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return regex;
}

BOOL CRHasCollaboration(NSString *name) {
    return name.length && [Separator() firstMatchInString:name options:0 range:NSMakeRange(0,name.length)] != nil;
}

// Limit the guest to its own parentheses or to the next version suffix.
// A literal & inside a name such as C&K is never a separator.
static NSTextCheckingResult *Feature(NSString *title) {
    if (!title.length || [title rangeOfString:@"f" options:NSCaseInsensitiveSearch].location == NSNotFound) return nil;
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
            @"(?:[（(【\\[]\\s*|\\s+)(?:feat(?:uring)?|ft)(?:\\.\\s*|\\s+)([^()（）【】\\[\\]]+?)(?:[)）】\\]]|(?=\\s+[（(【\\[]|$))"
            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return [regex firstMatchInString:title options:0 range:NSMakeRange(0,title.length)];
}

static NSArray<NSValue *> *Parts(NSString *text) {
    NSMutableArray *ranges = [NSMutableArray new];
    NSUInteger start = 0;
    for (NSTextCheckingResult *separator in [Separator() matchesInString:text options:0 range:NSMakeRange(0,text.length)]) {
        if (separator.range.location > start)
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(start,separator.range.location-start)]];
        start = NSMaxRange(separator.range);
    }
    if (text.length > start) [ranges addObject:[NSValue valueWithRange:NSMakeRange(start,text.length-start)]];
    return ranges;
}

static void Add(NSMutableDictionary *table, NSString *raw, NSString *value) {
    if (!raw.length || !value.length) return;
    NSString *other = table[raw];
    if (!other) table[raw] = value;
    else if (other.length && ![other isEqual:value]) {
        if ([other caseInsensitiveCompare:value] != NSOrderedSame) table[raw] = @"";
        else if ([other compare:value] == NSOrderedAscending) table[raw] = value;
    }
}

static void LearnCredit(NSMutableDictionary *aliases, NSString *raw, NSString *localized) {
    if (!raw.length || !localized.length || [raw isEqual:localized]) return;
    NSArray<NSValue *> *from = Parts(raw), *to = Parts(localized);
    if (!from.count || from.count != to.count) return;
    // Don't teach global aliases if the same names occur in a different order.
    for (NSUInteger i=0; i<from.count; ++i) {
        NSString *name = [raw substringWithRange:from[i].rangeValue];
        if (![name isEqual:[localized substringWithRange:to[i].rangeValue]] &&
            [localized rangeOfString:name options:NSCaseInsensitiveSearch].location != NSNotFound) return;
    }
    for (NSUInteger i=0; i<from.count; ++i) {
        NSString *name = [raw substringWithRange:from[i].rangeValue];
        NSString *value = [localized substringWithRange:to[i].rangeValue];
        if (name.length > 1 && ![name isEqual:value]) Add(aliases,name,value);
    }
}

@implementation CRNames {
    NSDictionary *_fields, *_ids, *_aliases;
    BOOL _enabled, _artists;
}

- (instancetype)initWithRecords:(NSDictionary *)records display:(NSDictionary *)display preferences:(NSDictionary *)prefs {
    if (!(self = [super init])) return nil;
    _enabled = ![prefs[@"enabled"] isEqual:@NO];
    _artists = _enabled && ![prefs[@"artist"] isEqual:@NO];
    if (!_enabled) return self;
    NSMutableDictionary *fields = [NSMutableDictionary new], *ids = [NSMutableDictionary new];
    NSMutableDictionary *aliases = [NSMutableDictionary new];
    for (NSString *field in @[@"artist",@"song",@"album"]) {
        ids[field] = [NSMutableDictionary new];
        if (![prefs[field] isEqual:@NO]) fields[field] = [NSMutableDictionary new];
    }
    for (NSString *key in records) {
        NSDictionary *record = records[key], *names = display[key];
        NSString *kind = record[@"jp"][@"kind"] ?: names[@"kind"];
        if (!kind || !ids[kind]) continue;
        NSString *target = names[kind];
        Add(ids[kind],target,key);
        NSTextCheckingResult *feat = Feature(target);
        for (NSString *country in @[@"jp",@"us",@"hk",@"tw",@"cn",@"kr"]) {
            NSDictionary *row = record[country];
            NSString *raw = row[kind];
            if (!raw.length) continue;
            Add(ids[kind],raw,key);
            Add(fields[kind],raw,target);
            if ([kind isEqual:@"song"] && _artists && names[@"artist"]) {
                NSString *credit = row[@"artist"], *dest = names[@"artist"];
                if (CRHasCollaboration(credit) && CRHasCollaboration(dest)) {
                    Add(fields[@"artist"],credit,dest);
                    LearnCredit(aliases,credit,dest);
                } else if (!CRHasCollaboration(credit) && !CRHasCollaboration(dest)) {
                    // A regional song match can arrive before its artist record.
                    // A standalone catalog entry still takes precedence.
                    Add(aliases,credit,dest);
                }
            }
            if (feat && ![raw isEqual:target]) {
                NSTextCheckingResult *other = Feature(raw);
                if (other) LearnCredit(aliases,[raw substringWithRange:[other rangeAtIndex:1]],
                                       [target substringWithRange:[feat rangeAtIndex:1]]);
            }
        }
    }
    _fields = fields;
    _ids = ids;
    _aliases = aliases;
    return self;
}

- (NSString *)identifierFor:(NSString *)raw field:(NSString *)field {
    if (!raw.length || !field) return nil;
    NSString *key = _ids[field][raw];
    return key.length ? key : nil;
}

- (NSString *)artist:(NSString *)raw candidate:(NSString *)candidate {
    if (!raw.length) return raw;
    NSString *whole = _fields[@"artist"][raw];
    if (!CRHasCollaboration(raw)) {
        if (candidate.length) return candidate;
        if (whole) return whole.length ? whole : raw;
        NSString *known = _aliases[raw];
        return known.length ? known : raw;
    }
    NSArray<NSValue *> *parts = Parts(raw);
    if (candidate.length && Parts(candidate).count == parts.count) return candidate;
    if (whole.length && Parts(whole).count == parts.count) return whole;
    NSMutableString *result = [raw mutableCopy];
    for (NSValue *part in parts.reverseObjectEnumerator) {
        NSString *name = [raw substringWithRange:part.rangeValue];
        NSString *value = _fields[@"artist"][name] ?: _aliases[name];
        if (!value && !part.rangeValue.location && candidate.length && !CRHasCollaboration(candidate)) value = candidate;
        if (value.length && !CRHasCollaboration(value)) [result replaceCharactersInRange:part.rangeValue withString:value];
    }
    return result;
}

- (NSString *)text:(NSString *)raw field:(NSString *)field candidate:(NSString *)candidate {
    if (!_enabled || !raw.length || !field || !_fields[field]) return raw;
    if ([field isEqual:@"artist"]) return [self artist:raw candidate:candidate];
    NSString *target = candidate.length ? candidate : _fields[field][raw];
    if (!target.length) target = raw;
    NSTextCheckingResult *source = Feature(raw), *dest = Feature(target);
    if (!source && !dest) return target;
    if (source && !dest) {
        // A localized edition sometimes omits the entire featuring clause.
        NSString *suffix = [raw substringWithRange:source.range];
        target = [target stringByAppendingFormat:@"%@%@",[suffix hasPrefix:@" "] ? @"" : @" ",suffix];
        dest = Feature(target);
    }
    if (!dest) return target;
    NSRange range = [dest rangeAtIndex:1];
    NSString *guest = [target substringWithRange:range];
    if (source) {
        NSString *original = [raw substringWithRange:[source rangeAtIndex:1]];
        if (Parts(original).count > Parts(guest).count) guest = original;
    }
    // A regional title is authoritative. Only fill names it left unchanged.
    if (!source || [guest isEqual:[raw substringWithRange:[source rangeAtIndex:1]]])
        guest = [self artist:guest candidate:nil];
    return [target stringByReplacingCharactersInRange:range withString:guest];
}

- (NSString *)header:(NSString *)raw {
    if (!_enabled || !raw.length) return raw;
    NSMutableArray *components = [[raw componentsSeparatedByString:@" · "] mutableCopy];
    for (NSUInteger i=0; i<components.count; i++) {
        NSString *part = components[i], *replacement = nil;
        for (NSString *field in @[@"artist",@"album",@"song"]) {
            if (!_fields[field][part]) continue;
            NSString *mapped = [self text:part field:field candidate:nil];
            if (replacement && ![replacement isEqual:mapped]) { replacement = part; break; }
            replacement = mapped;
        }
        if (!replacement) {
            NSTextCheckingResult *feat = Feature(part);
            if (feat && ![[part substringWithRange:feat.range] hasPrefix:@" "])
                replacement = [self text:part field:@"song" candidate:nil];
            else if (_artists && (CRHasCollaboration(part) || _aliases[part]))
                replacement = [self artist:part candidate:nil];
        }
        if (replacement.length) components[i] = replacement;
    }
    return [components componentsJoinedByString:@" · "];
}
@end
