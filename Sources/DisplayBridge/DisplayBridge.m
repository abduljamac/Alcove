#import "DisplayBridge.h"
#import <dlfcn.h>

// Private interfaces are resolved at runtime. Never hard-link undocumented classes.
@protocol ScreenDescription
@property(copy) NSString *name;
@property unsigned int vendorID, productID, serialNum, serialNumber, maxPixelsWide, maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(strong) dispatch_queue_t queue;
@end
@protocol ScreenMode
- (id)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)frequency;
@end
@protocol ScreenSettings
@property(strong) NSArray *modes;
@property unsigned int hiDPI;
@end
@protocol ScreenHandle
- (id)initWithDescriptor:(id)description;
- (BOOL)applySettings:(id)settings;
@property(readonly) unsigned int displayID;
@end

@implementation AlcoveDisplay {
    id<ScreenHandle> _handle;
}
- (instancetype)initWithName:(NSString *)name width:(uint32_t)width height:(uint32_t)height scale:(uint32_t)scale {
    self = [super init];
    if (!self || width < 800 || height < 600 || width > 2560 || height > 1600 ||
        (scale != 1 && scale != 2)) return nil;
    @try {
        id<ScreenDescription> desc = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        id<ScreenSettings> settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        id mode = [(id<ScreenMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc]
                  initWithWidth:width height:height refreshRate:60.0];
        if (!desc || !settings || !mode) return nil;
        desc.name = name;
        desc.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        desc.vendorID = 0x414c;
        desc.productID = 1;
        desc.serialNum = arc4random() | 1;
        if ([(id)desc respondsToSelector:@selector(setSerialNumber:)]) desc.serialNumber = desc.serialNum;
        desc.maxPixelsWide = width * scale;
        desc.maxPixelsHigh = height * scale;
        desc.sizeInMillimeters = CGSizeMake(width * 0.24, height * 0.24);
        desc.redPrimary = CGPointMake(.64, .33);
        desc.greenPrimary = CGPointMake(.30, .60);
        desc.bluePrimary = CGPointMake(.15, .06);
        desc.whitePoint = CGPointMake(.3127, .329);
        settings.hiDPI = scale == 2;
        settings.modes = @[mode];
        _handle = [(id<ScreenHandle>)[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:desc];
        if (![_handle applySettings:settings] || !_handle.displayID) return nil;
        _identifier = _handle.displayID;
        return self;
    } @catch (NSException *error) {
        return nil;
    }
}
@end

CGWindowID AlcoveWindowID(AXUIElementRef element) {
    typedef AXError (*Lookup)(AXUIElementRef, CGWindowID *);
    static Lookup lookup;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lookup = (Lookup)dlsym(RTLD_DEFAULT, "_AXUIElementGetWindow"); });
    CGWindowID window = 0;
    return lookup && lookup(element, &window) == kAXErrorSuccess ? window : 0;
}
