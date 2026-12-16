#ifndef QYOverlay_h
#define QYOverlay_h

#import "QYCommon.h"

@interface QYOverlayController : NSObject
+ (instancetype)shared;
- (void)show;
@end

#endif /* QYOverlay_h */
