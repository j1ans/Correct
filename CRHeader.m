#import "Correct-Bridging-Header.h"
#import <dlfcn.h>
#import <substrate.h>

typedef struct { uintptr_t words[2]; } CRSwiftString;
typedef void __attribute__((swiftcall)) CRUpdate(CRSwiftString, const void *, void * __attribute__((swift_context)));
static CRUpdate *original;
extern bool CRTryHeader(const void *key, const void *value, void *owner);

void CRForwardHeader(const void *key, const void *value, void *owner) {
    original(*(const CRSwiftString *)key, value, owner);
}

static void __attribute__((swiftcall)) Update(CRSwiftString key, const void *value,
                                             void *owner __attribute__((swift_context))) {
    if (!value || !CRTryHeader(&key,value,owner)) original(key,value,owner);
}

void CRInstallHeader(void) {
    // Bind by exact Swift signature only. Other Music versions can keep their header.
    if (!NSClassFromString(@"MusicJSCore.JSHeaderItem")) return;
    void *symbol = dlsym(RTLD_DEFAULT, "$s11MusicJSCore12JSHeaderItemC14updateProperty_5valueySS_ypSgtF");
    if (symbol) MSHookFunction(symbol,(void *)Update,(void **)&original);
}
