#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, OrcaPlacementMode) {
    OrcaPlacementModeOriginal,
    OrcaPlacementModeAutomatic,
    OrcaPlacementModeFitOnBed,
    OrcaPlacementModeOptimized,
};

@interface OrcaPlatePreview : NSObject

@property(nonatomic, copy, readonly) NSData *layoutJSON;
@property(nonatomic, copy, readonly) NSArray<NSData *> *positions;
@property(nonatomic, copy, readonly) NSArray<NSData *> *normals;

@end

@interface OrcaGeometryProfile : NSObject

@property(nonatomic, copy, readonly) NSString *printer;
@property(nonatomic, copy, readonly) NSString *process;
@property(nonatomic, copy, readonly) NSString *filament;

- (instancetype)initWithPrinter:(NSString *)printer process:(NSString *)process filament:(NSString *)filament
    NS_SWIFT_NAME(init(printer:process:filament:));

@end

@interface OrcaBridge : NSObject

@property(class, nonatomic, readonly, getter=isAvailable) BOOL available;

+ (nullable OrcaPlatePreview *)previewProject:(NSURL *)project
                                    plateIndex:(NSInteger)plateIndex
                                geometryProfile:(nullable OrcaGeometryProfile *)geometryProfile
                                     placement:(OrcaPlacementMode)placement
                                excludedObjects:(NSArray<NSNumber *> *)excludedObjects
                                   includeMesh:(BOOL)includeMesh
                                     resources:(NSURL *)resources
                                          data:(NSURL *)data
                                         error:(NSError **)error
    NS_SWIFT_NAME(preview(project:plateIndex:geometryProfile:placement:excludedObjects:includeMesh:resources:data:));

+ (BOOL)sliceProject:(NSURL *)project
          plateIndex:(NSInteger)plateIndex
     geometryProfile:(nullable OrcaGeometryProfile *)geometryProfile
           placement:(OrcaPlacementMode)placement
      excludedObjects:(NSArray<NSNumber *> *)excludedObjects
      filamentPresets:(NSDictionary<NSNumber *, NSString *> *)filamentPresets
           resources:(NSURL *)resources
                data:(NSURL *)data
              output:(NSURL *)output
             package:(nullable NSURL *)package
            warnings:(NSArray<NSString *> * _Nullable * _Nullable)warnings
               error:(NSError **)error
    NS_SWIFT_NAME(slice(project:plateIndex:geometryProfile:placement:excludedObjects:filamentPresets:resources:data:output:package:warnings:));

@end

NS_ASSUME_NONNULL_END
