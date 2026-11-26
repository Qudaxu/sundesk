#ifndef CGVirtualDisplayPrivate_h
#define CGVirtualDisplayPrivate_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// Private CoreGraphics classes resolved dynamically via NSClassFromString at runtime.
@interface CGVirtualDisplayMode : NSObject
@property (readonly, nonatomic) unsigned int width;
@property (readonly, nonatomic) unsigned int height;
@property (readonly, nonatomic) double refreshRate;
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic, nullable) dispatch_queue_t queue;
@property (retain, nonatomic, nullable) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int vendorID;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int serialNumber;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic) CGPoint whitePoint;
@property (copy, nonatomic, nullable) void (^terminationHandler)(id display, NSError * _Nullable error);
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic, nullable) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

/// Strongly-typed mode specification exposed to Swift.
@interface SDVirtualDisplayModeSpec : NSObject
@property (readonly, nonatomic) uint32_t width;
@property (readonly, nonatomic) uint32_t height;
@property (readonly, nonatomic) double refreshRate;
- (instancetype)initWithWidth:(uint32_t)width
                       height:(uint32_t)height
                  refreshRate:(double)refreshRate NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/// Configuration descriptor for creating a SunDeck virtual display.
@interface SDVirtualDisplayConfiguration : NSObject
@property (copy, nonatomic) NSString *name;
@property (nonatomic) uint32_t maxPixelsWide;
@property (nonatomic) uint32_t maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t serialNum;
@property (nonatomic) BOOL hiDPI;
@property (copy, nonatomic) NSArray<SDVirtualDisplayModeSpec *> *modes;
- (instancetype)init;
@end

/// Owns a live CGVirtualDisplay instance. Releasing or invalidating destroys the display.
@interface SDVirtualDisplayHandle : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
@property (readonly, nonatomic) uint32_t maxPixelsWide;
@property (readonly, nonatomic) uint32_t maxPixelsHigh;
@property (readonly, nonatomic) BOOL isValid;

+ (BOOL)isRuntimeSupported;

- (nullable instancetype)initWithConfiguration:(SDVirtualDisplayConfiguration *)configuration
                              terminationQueue:(dispatch_queue_t)queue
                            terminationHandler:(void (^ _Nullable)(CGDirectDisplayID displayID, NSError * _Nullable error))handler
                                         error:(NSError * _Nullable * _Nullable)outError NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (BOOL)applyModes:(NSArray<SDVirtualDisplayModeSpec *> *)modes
             hiDPI:(BOOL)hiDPI
             error:(NSError * _Nullable * _Nullable)outError;

- (void)invalidate;
@end

NS_ASSUME_NONNULL_END

#endif /* CGVirtualDisplayPrivate_h */
