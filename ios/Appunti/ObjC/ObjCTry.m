#import "ObjCTry.h"

@implementation ObjCTry
+ (BOOL)run:(NS_NOESCAPE void (^)(void))block error:(NSError **)error {
    @try {
        block();
        return YES;
    } @catch (NSException *e) {
        if (error) {
            *error = [NSError errorWithDomain:e.name code:0
                                     userInfo:@{NSLocalizedDescriptionKey: e.reason ?: e.name}];
        }
        return NO;
    }
}
@end
