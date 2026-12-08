#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a block and turns an Objective-C exception into a Swift error. AVAudioEngine reports
/// some failures (e.g. installTap with an unexpected format) only by raising an NSException,
/// which Swift cannot catch: without this the app would crash.
@interface ObjCTry : NSObject
+ (BOOL)run:(NS_NOESCAPE void (^)(void))block error:(NSError **)error;
@end

NS_ASSUME_NONNULL_END
