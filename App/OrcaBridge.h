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

+ (nullable NSDictionary<NSString *, NSString *> *)projectOptions:(NSURL *)project
                                                        plateIndex:(NSInteger)plateIndex
                                                   geometryProfile:(nullable OrcaGeometryProfile *)geometryProfile
                                                     processPreset:(nullable NSString *)processPreset
                                                         resources:(NSURL *)resources
                                                              data:(NSURL *)data
                                                             error:(NSError **)error
    NS_SWIFT_NAME(options(project:plateIndex:geometryProfile:processPreset:resources:data:));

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
    physicalExtruders:(NSDictionary<NSNumber *, NSNumber *> *)physicalExtruders
        processPreset:(nullable NSString *)processPreset
       processOptions:(NSDictionary<NSString *, NSString *> *)processOptions
           resources:(NSURL *)resources
                data:(NSURL *)data
              output:(NSURL *)output
             package:(nullable NSURL *)package
       layerPreview:(NSURL *)layerPreview
   estimatedSeconds:(double * _Nullable)estimatedSeconds
            warnings:(NSArray<NSString *> * _Nullable * _Nullable)warnings
               error:(NSError **)error
    NS_SWIFT_NAME(slice(project:plateIndex:geometryProfile:placement:excludedObjects:filamentPresets:physicalExtruders:processPreset:processOptions:resources:data:output:package:layerPreview:estimatedSeconds:warnings:));

+ (BOOL)readGCodePreview:(NSURL *)gcode output:(NSURL *)output error:(NSError **)error
    NS_SWIFT_NAME(readPreview(gcode:output:));

@end

NS_ASSUME_NONNULL_END
