#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>

NS_ASSUME_NONNULL_BEGIN
// The display exists only while this handle is retained.
@interface AlcoveDisplay : NSObject
@property (nonatomic, readonly) CGDirectDisplayID identifier;
- (nullable instancetype)initWithName:(NSString *)name
                                width:(uint32_t)width
                               height:(uint32_t)height
                                scale:(uint32_t)scale;
@end
CGWindowID AlcoveWindowID(AXUIElementRef element);
NS_ASSUME_NONNULL_END
