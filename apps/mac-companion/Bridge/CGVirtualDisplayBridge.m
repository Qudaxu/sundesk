#import "CGVirtualDisplayPrivate.h"

static NSString * const SDVirtualDisplayErrorDomain = @"com.sundeck.virtualdisplay";

typedef NS_ENUM(NSInteger, SDVirtualDisplayBridgeErrorCode) {
    SDVirtualDisplayBridgeErrorUnsupported = 1,
    SDVirtualDisplayBridgeErrorCreationFailed = 2,
    SDVirtualDisplayBridgeErrorApplySettingsFailed = 3,
    SDVirtualDisplayBridgeErrorInvalidState = 4,
};

static NSError *SDMakeError(SDVirtualDisplayBridgeErrorCode code, NSString *message) {
    return [NSError errorWithDomain:SDVirtualDisplayErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation SDVirtualDisplayModeSpec

- (instancetype)initWithWidth:(uint32_t)width
                       height:(uint32_t)height
                  refreshRate:(double)refreshRate {
    self = [super init];
    if (self) {
        _width = width;
        _height = height;
        _refreshRate = refreshRate;
    }
    return self;
}

@end

@implementation SDVirtualDisplayConfiguration

- (instancetype)init {
    self = [super init];
    if (self) {
        _name = @"SunDeck Virtual Display";
        _maxPixelsWide = 2560;
        _maxPixelsHigh = 1600;
        _sizeInMillimeters = CGSizeMake(600.0, 375.0);
        _vendorID = 0x5344;  // 'SD'
        _productID = 0x0001;
        _serialNum = 1;
        _hiDPI = YES;
        _modes = @[];
    }
    return self;
}

@end

@interface SDVirtualDisplayHandle () {
    id _virtualDisplay;
    CGDirectDisplayID _displayID;
    uint32_t _maxPixelsWide;
    uint32_t _maxPixelsHigh;
    BOOL _invalidated;
}
@end

@implementation SDVirtualDisplayHandle

+ (BOOL)isRuntimeSupported {
    return NSClassFromString(@"CGVirtualDisplayDescriptor") != Nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != Nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != Nil &&
           NSClassFromString(@"CGVirtualDisplay") != Nil;
}

+ (nullable NSArray<CGVirtualDisplayMode *> *)buildPrivateModes:(NSArray<SDVirtualDisplayModeSpec *> *)specs {
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (modeClass == Nil) {
        return nil;
    }
    NSMutableArray<CGVirtualDisplayMode *> *result = [NSMutableArray arrayWithCapacity:specs.count];
    for (SDVirtualDisplayModeSpec *spec in specs) {
        id allocated = [modeClass alloc];
        CGVirtualDisplayMode *mode = [(CGVirtualDisplayMode *)allocated initWithWidth:(unsigned int)spec.width
                                                                             height:(unsigned int)spec.height
                                                                        refreshRate:spec.refreshRate];
        if (mode != nil) {
            [result addObject:mode];
        }
    }
    return [result copy];
}

- (nullable instancetype)initWithConfiguration:(SDVirtualDisplayConfiguration *)configuration
                              terminationQueue:(dispatch_queue_t)queue
                            terminationHandler:(void (^ _Nullable)(CGDirectDisplayID displayID, NSError * _Nullable error))handler
                                         error:(NSError * _Nullable * _Nullable)outError {
    self = [super init];
    if (!self) {
        return nil;
    }

    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");

    if (descriptorClass == Nil || settingsClass == Nil || displayClass == Nil || modeClass == Nil) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorUnsupported,
                                    @"CGVirtualDisplay private classes are unavailable on this macOS version.");
        }
        return nil;
    }

    if (configuration.modes.count == 0) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorCreationFailed,
                                    @"At least one display mode is required.");
        }
        return nil;
    }

    CGVirtualDisplayDescriptor *descriptor = [[descriptorClass alloc] init];
    descriptor.name = configuration.name;
    descriptor.maxPixelsWide = (unsigned int)configuration.maxPixelsWide;
    descriptor.maxPixelsHigh = (unsigned int)configuration.maxPixelsHigh;
    descriptor.sizeInMillimeters = configuration.sizeInMillimeters;
    descriptor.vendorID = (unsigned int)configuration.vendorID;
    descriptor.productID = (unsigned int)configuration.productID;
    descriptor.serialNum = (unsigned int)configuration.serialNum;
    if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) {
        descriptor.serialNumber = (unsigned int)configuration.serialNum;
    }

    // Standard sRGB primaries.
    descriptor.redPrimary = CGPointMake(0.6400, 0.3300);
    descriptor.greenPrimary = CGPointMake(0.3000, 0.6000);
    descriptor.bluePrimary = CGPointMake(0.1500, 0.0600);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

    descriptor.queue = queue;
    if (descriptor.queue == nil && [descriptor respondsToSelector:@selector(setDispatchQueue:)]) {
        [descriptor setDispatchQueue:queue];
    }

    __weak typeof(self) weakSelf = self;
    if (handler != nil) {
        descriptor.terminationHandler = ^(id display, NSError * _Nullable error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            CGDirectDisplayID terminatedID = kCGNullDirectDisplay;
            if (strongSelf != nil) {
                @synchronized(strongSelf) {
                    terminatedID = strongSelf->_displayID;
                    strongSelf->_invalidated = YES;
                    strongSelf->_virtualDisplay = nil;
                }
            } else if ([display respondsToSelector:@selector(displayID)]) {
                terminatedID = [(CGVirtualDisplay *)display displayID];
            }
            handler(terminatedID, error);
        };
    }

    CGVirtualDisplay *display = [(CGVirtualDisplay *)[displayClass alloc] initWithDescriptor:descriptor];
    if (display == nil || display.displayID == kCGNullDirectDisplay) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorCreationFailed,
                                    @"CGVirtualDisplay initialization returned nil or kCGNullDirectDisplay.");
        }
        return nil;
    }

    _virtualDisplay = display;
    _displayID = display.displayID;
    _maxPixelsWide = configuration.maxPixelsWide;
    _maxPixelsHigh = configuration.maxPixelsHigh;
    _invalidated = NO;

    NSError *applyError = nil;
    if (![self applyModes:configuration.modes hiDPI:configuration.hiDPI error:&applyError]) {
        [self invalidate];
        if (outError) {
            *outError = applyError ?: SDMakeError(SDVirtualDisplayBridgeErrorApplySettingsFailed,
                                                  @"Failed to apply initial virtual display settings.");
        }
        return nil;
    }

    return self;
}

- (BOOL)applyModes:(NSArray<SDVirtualDisplayModeSpec *> *)modes
             hiDPI:(BOOL)hiDPI
             error:(NSError * _Nullable * _Nullable)outError {
    CGVirtualDisplay *display = nil;
    @synchronized(self) {
        if (_invalidated || _virtualDisplay == nil) {
            if (outError) {
                *outError = SDMakeError(SDVirtualDisplayBridgeErrorInvalidState,
                                        @"Virtual display handle has already been invalidated.");
            }
            return NO;
        }
        display = (CGVirtualDisplay *)_virtualDisplay;
    }

    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    if (settingsClass == Nil) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorUnsupported,
                                    @"CGVirtualDisplaySettings class is unavailable.");
        }
        return NO;
    }

    NSArray<CGVirtualDisplayMode *> *privateModes = [SDVirtualDisplayHandle buildPrivateModes:modes];
    if (privateModes == nil || privateModes.count == 0) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorApplySettingsFailed,
                                    @"Failed to build private CGVirtualDisplayMode objects.");
        }
        return NO;
    }

    CGVirtualDisplaySettings *settings = [[settingsClass alloc] init];
    settings.hiDPI = hiDPI ? 1 : 0;
    settings.modes = privateModes;

    BOOL applied = [display applySettings:settings];
    if (!applied) {
        if (outError) {
            *outError = SDMakeError(SDVirtualDisplayBridgeErrorApplySettingsFailed,
                                    @"CGVirtualDisplay applySettings: returned NO.");
        }
        return NO;
    }

    return YES;
}

- (CGDirectDisplayID)displayID {
    @synchronized(self) {
        return _displayID;
    }
}

- (uint32_t)maxPixelsWide {
    @synchronized(self) {
        return _maxPixelsWide;
    }
}

- (uint32_t)maxPixelsHigh {
    @synchronized(self) {
        return _maxPixelsHigh;
    }
}

- (BOOL)isValid {
    @synchronized(self) {
        return !_invalidated && _virtualDisplay != nil && _displayID != kCGNullDirectDisplay;
    }
}

- (void)invalidate {
    @synchronized(self) {
        if (_invalidated) {
            return;
        }
        _invalidated = YES;
        _virtualDisplay = nil;
    }
}

- (void)dealloc {
    [self invalidate];
}

@end
