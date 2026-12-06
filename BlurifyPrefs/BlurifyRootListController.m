#import "BlurifyRootListController.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <spawn.h>
#import <unistd.h>

extern char **environ;

@implementation BlurifyRootListController

- (NSArray *)specifiers {
    NSArray *specifiers = [super specifiers];
    if (specifiers.count == 0) {
        specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setSpecifiers:specifiers];
    }
    return specifiers;
}

// Getter for the "Version" cell in Root.plist.
- (id)versionString:(id)specifier {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return version ? [@"v" stringByAppendingString:version] : @"";
}

- (void)respring {
    // Preferred: ask SpringBoard to relaunch itself through FrontBoardServices.
    dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);

    Class actionClass  = objc_getClass("SBSRelaunchAction");
    Class serviceClass = objc_getClass("FBSSystemService");
    SEL makeSel    = NSSelectorFromString(@"actionWithReason:options:targetURL:");
    SEL sharedSel  = NSSelectorFromString(@"sharedService");
    SEL sendSel    = NSSelectorFromString(@"sendActions:withResult:");

    if (actionClass && serviceClass &&
        [actionClass respondsToSelector:makeSel] && [serviceClass respondsToSelector:sharedSel]) {
        // options 4 = fade-to-black transition
        id action = ((id (*)(Class, SEL, NSString *, NSUInteger, NSURL *))objc_msgSend)
            (actionClass, makeSel, @"Blurify", 4, nil);
        id service = ((id (*)(Class, SEL))objc_msgSend)(serviceClass, sharedSel);
        if (action && service && [service respondsToSelector:sendSel]) {
            ((void (*)(id, SEL, NSSet *, id))objc_msgSend)(service, sendSel, [NSSet setWithObject:action], nil);
            return;
        }
    }

    // Fallback: killall by absolute path (rootless first, then rootful).
    const char *paths[] = { "/var/jb/usr/bin/killall", "/usr/bin/killall", NULL };
    for (int i = 0; paths[i]; i++) {
        if (access(paths[i], X_OK) != 0) continue;
        char *const arguments[] = { (char *)paths[i], "SpringBoard", NULL };
        pid_t pid = 0;
        if (posix_spawn(&pid, paths[i], NULL, NULL, arguments, environ) == 0) return;
    }
}

@end
