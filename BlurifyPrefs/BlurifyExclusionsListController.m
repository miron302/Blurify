#import "BlurifyExclusionsListController.h"

@implementation BlurifyExclusionsListController

- (NSArray *)specifiers {
    NSArray *specifiers = [super specifiers];
    if (specifiers.count == 0) {
        specifiers = [self loadSpecifiersFromPlistName:@"Exclusions" target:self];
        [self setSpecifiers:specifiers];
    }
    return specifiers;
}

@end
