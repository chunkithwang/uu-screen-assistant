#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayMode : NSObject
@property (readonly, nonatomic) unsigned int width;
@property (readonly, nonatomic) unsigned int height;
@property (readonly, nonatomic) double refreshRate;
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic) unsigned int hiDPI;
@property (retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic) CGPoint whitePoint;
@property (copy, nonatomic) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplay : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

static dispatch_queue_t UUVirtualDisplayQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("local.uudisplay.virtualdisplay", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

int32_t UUVirtualDisplaySupported(void) {
    return (NSClassFromString(@"CGVirtualDisplay") != nil &&
            NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
            NSClassFromString(@"CGVirtualDisplaySettings") != nil &&
            NSClassFromString(@"CGVirtualDisplayMode") != nil) ? 1 : 0;
}

void *UUVirtualDisplayCreate(
    uint32_t vendorID,
    uint32_t productID,
    uint32_t serialNum,
    const char *name,
    uint32_t maxPixelsWide,
    uint32_t maxPixelsHigh
) {
    @autoreleasepool {
        Class descCls = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class dispCls = NSClassFromString(@"CGVirtualDisplay");
        if (!descCls || !dispCls) return NULL;

        CGVirtualDisplayDescriptor *desc = [[descCls alloc] init];
        if (!desc) return NULL;
        desc.queue = UUVirtualDisplayQueue();
        desc.name = name ? [NSString stringWithUTF8String:name] : @"UU 虚拟屏";
        desc.maxPixelsWide = maxPixelsWide;
        desc.maxPixelsHigh = maxPixelsHigh;
        desc.sizeInMillimeters = CGSizeMake(600, 340);
        desc.vendorID = vendorID;
        desc.productID = productID;
        desc.serialNum = serialNum;
        desc.redPrimary = CGPointMake(0.64, 0.33);
        desc.greenPrimary = CGPointMake(0.30, 0.60);
        desc.bluePrimary = CGPointMake(0.15, 0.06);
        desc.whitePoint = CGPointMake(0.3127, 0.3290);

        CGVirtualDisplay *display = [[dispCls alloc] initWithDescriptor:desc];
        if (!display || display.displayID == 0) return NULL;
        return (void *)CFBridgingRetain(display);
    }
}

uint32_t UUVirtualDisplayGetID(void *handle) {
    if (!handle) return 0;
    @autoreleasepool {
        CGVirtualDisplay *display = (__bridge CGVirtualDisplay *)handle;
        return display.displayID;
    }
}

int32_t UUVirtualDisplayApplyModes(
    void *handle,
    const uint32_t *widths,
    const uint32_t *heights,
    int32_t count,
    int32_t hiDPI
) {
    if (!handle || !widths || !heights || count <= 0) return 0;
    @autoreleasepool {
        Class settingsCls = NSClassFromString(@"CGVirtualDisplaySettings");
        Class modeCls = NSClassFromString(@"CGVirtualDisplayMode");
        if (!settingsCls || !modeCls) return 0;

        NSMutableArray<CGVirtualDisplayMode *> *modes = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
        for (int32_t i = 0; i < count; i++) {
            CGVirtualDisplayMode *m = [[modeCls alloc] initWithWidth:widths[i] height:heights[i] refreshRate:60.0];
            if (m) [modes addObject:m];
        }
        if (modes.count == 0) return 0;

        CGVirtualDisplaySettings *settings = [[settingsCls alloc] init];
        settings.hiDPI = hiDPI ? 1 : 0;
        settings.modes = modes;

        CGVirtualDisplay *display = (__bridge CGVirtualDisplay *)handle;
        return [display applySettings:settings] ? 1 : 0;
    }
}

void UUVirtualDisplayDestroy(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        CFBridgingRelease(handle);
    }
}
