#import "OrcaBridge.h"

#if PRINTLAN_ORCA
#include <OrcaCore/OrcaMobile.hpp>
#include <OrcaCore/Session.hpp>
#include <os/proc.h>
#include <stdexcept>

namespace Slic3r { void set_temporary_dir(const std::string &path); }

using namespace Slic3r::Mobile;

static void openPlate(Session& session, NSURL *project, NSInteger plateIndex, OrcaGeometryProfile *profile) {
    Slic3r::set_temporary_dir(NSTemporaryDirectory().fileSystemRepresentation);
    session.set_thread_limit(2);
    session.load_presets();
    if (profile) {
        if (!session.select_preset(PresetKind::Printer, profile.printer.UTF8String) ||
            !session.select_preset(PresetKind::Process, profile.process.UTF8String) ||
            !session.select_filament(0, profile.filament.UTF8String)) {
            throw std::runtime_error("Orca kon het gekozen printer- of filamentprofiel niet laden.");
        }
        session.import(project.fileSystemRepresentation);
        return;
    }
    const auto plates = session.open_project(project.fileSystemRepresentation);
    if (plateIndex < 0 || static_cast<size_t>(plateIndex) >= plates.size()) {
        throw std::runtime_error("Orca kan de gekozen bouwplaat niet vinden.");
    }
    const auto &plate = plates[static_cast<size_t>(plateIndex)];
    if (!session.select_plate(plate.id) || plate.object_count == 0) {
        throw std::runtime_error("De gekozen bouwplaat bevat geen printbaar model.");
    }
}

static Session::PlacementMode nativePlacement(OrcaPlacementMode mode) {
    switch (mode) {
        case OrcaPlacementModeAutomatic: return Session::PlacementMode::Automatic;
        case OrcaPlacementModeFitOnBed: return Session::PlacementMode::FitOnBed;
        case OrcaPlacementModeOptimized: return Session::PlacementMode::Optimized;
        case OrcaPlacementModeOriginal: return Session::PlacementMode::Original;
    }
    return Session::PlacementMode::Original;
}

struct PrintPart {
    unsigned long id;
    std::size_t instance;
    std::string name;
};

static std::vector<PrintPart> printParts(const Session& session) {
    std::vector<PrintPart> parts;
    for (const auto& object : session.objects()) {
        const auto count = session.object_instance_count(object.id);
        for (std::size_t index = 0; index < count; ++index) {
            std::string name = object.name;
            if (count > 1) name += " (" + std::to_string(index + 1) + ")";
            parts.push_back({object.id, index, std::move(name)});
        }
    }
    return parts;
}

static void excludeObjects(Session& session, const std::vector<PrintPart>& parts,
                           NSArray<NSNumber *> *excludedObjects) {
    if (excludedObjects.count == 0) return;
    if (excludedObjects.count >= parts.size())
        throw std::runtime_error("Laat minstens één onderdeel op de bouwplaat staan.");
    // Removing later copies first keeps the original indices of earlier copies intact.
    for (NSNumber *number in [excludedObjects reverseObjectEnumerator]) {
        const auto index = number.unsignedIntegerValue;
        if (index >= parts.size() || !session.remove_object_instance(parts[index].id, parts[index].instance))
            throw std::runtime_error("Orca kan een weggelaten onderdeel niet vinden.");
    }
}

static NSArray *serializeContour(const Session::PlateLayout::Contour& contour) {
    NSMutableArray *points = [NSMutableArray arrayWithCapacity:contour.size()];
    for (const auto& point : contour)
        [points addObject:@[@(point[0]), @(point[1])]];
    return points;
}

static NSArray *serializeContours(const std::vector<Session::PlateLayout::Contour>& contours) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:contours.size()];
    for (const auto& contour : contours)
        [result addObject:serializeContour(contour)];
    return result;
}
#endif

@implementation OrcaGeometryProfile

- (instancetype)initWithPrinter:(NSString *)printer process:(NSString *)process filament:(NSString *)filament {
    self = [super init];
    if (self) {
        _printer = [printer copy];
        _process = [process copy];
        _filament = [filament copy];
    }
    return self;
}

@end

@interface OrcaPlatePreview ()
@property(nonatomic, copy, readwrite) NSData *layoutJSON;
@property(nonatomic, copy, readwrite) NSArray<NSData *> *positions;
@property(nonatomic, copy, readwrite) NSArray<NSData *> *normals;
@end

@implementation OrcaPlatePreview
@end

@implementation OrcaBridge

+ (BOOL)isAvailable {
#if PRINTLAN_ORCA
    return YES;
#else
    return NO;
#endif
}

+ (OrcaPlatePreview *)previewProject:(NSURL *)project
                            plateIndex:(NSInteger)plateIndex
                        geometryProfile:(OrcaGeometryProfile *)geometryProfile
                             placement:(OrcaPlacementMode)placement
                        excludedObjects:(NSArray<NSNumber *> *)excludedObjects
                           includeMesh:(BOOL)includeMesh
                             resources:(NSURL *)resources
                                  data:(NSURL *)data
                                 error:(NSError **)error {
    NSString *message = @"Deze build bevat de Orca-engine nog niet.";
#if PRINTLAN_ORCA
    @synchronized(self) {
        try {
            // Session constructs presets using the global resource directories.
            set_directories(resources.fileSystemRepresentation, data.fileSystemRepresentation);
            Session session;
            openPlate(session, project, plateIndex, geometryProfile);
            const auto parts = printParts(session);
            NSMutableArray<NSString *> *partNames = [NSMutableArray arrayWithCapacity:parts.size()];
            for (const auto& part : parts) {
                [partNames addObject:[NSString stringWithUTF8String:part.name.c_str()] ?: @""];
            }
            excludeObjects(session, parts, excludedObjects);
            const auto mode = geometryProfile && placement == OrcaPlacementModeOriginal
                ? Session::PlacementMode::FitOnBed : nativePlacement(placement);
            const auto layout = session.place_current_plate(mode);
            NSMutableArray<NSData *> *positions = [NSMutableArray array];
            NSMutableArray<NSData *> *normals = [NSMutableArray array];
            NSMutableArray<NSNumber *> *plateFilaments = [NSMutableArray array];
            NSMutableArray<NSNumber *> *meshFilaments = [NSMutableArray array];
            // Keep the 2D preview available when a mesh would exceed the phone's preview budget.
            size_t remainingTriangles = 400000;
            const auto objects = session.objects();
            for (const auto& object : objects) {
                if (object.triangles == 0) continue;
                // Orca stores object filament assignments one-based. Zero inherits the first filament.
                const int filament = session.object_extruder(object.id);
                NSNumber *filamentIndex = @(filament > 0 ? filament - 1 : 0);
                [plateFilaments addObject:filamentIndex];
                if (!includeMesh) continue;
                const auto mesh = session.mesh(object.id, remainingTriangles);
                if (mesh.triangles == 0) {
                    [positions removeAllObjects];
                    [normals removeAllObjects];
                    [meshFilaments removeAllObjects];
                    includeMesh = NO;
                    continue;
                }
                remainingTriangles -= mesh.triangles;
                [meshFilaments addObject:filamentIndex];
                [positions addObject:[NSData dataWithBytes:mesh.positions.data()
                                                   length:mesh.positions.size() * sizeof(float)]];
                [normals addObject:[NSData dataWithBytes:mesh.normals.data()
                                                 length:mesh.normals.size() * sizeof(float)]];
            }

            NSData *json = [NSJSONSerialization dataWithJSONObject:@{
                @"bed": serializeContour(layout.bed),
                @"excluded": serializeContours(layout.excluded),
                @"objects": serializeContours(layout.objects),
                @"partNames": partNames,
                @"fits": @(layout.fits),
                @"plateFilaments": plateFilaments,
                @"meshFilaments": meshFilaments
            } options:0 error:error];
            if (!json) return nil;
            OrcaPlatePreview *preview = [OrcaPlatePreview new];
            preview.layoutJSON = json;
            preview.positions = positions;
            preview.normals = normals;
            return preview;
        } catch (const std::exception& exception) {
            message = [NSString stringWithUTF8String:exception.what()] ?: @"Orca kon de bouwplaat niet plaatsen.";
        } catch (...) {
            message = @"Orca kon de bouwplaat niet plaatsen.";
        }
    }
#endif
    if (error) *error = [NSError errorWithDomain:@"PrintLAN.Orca" code:2
                                       userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

+ (BOOL)sliceProject:(NSURL *)project
          plateIndex:(NSInteger)plateIndex
     geometryProfile:(OrcaGeometryProfile *)geometryProfile
           placement:(OrcaPlacementMode)placement
      excludedObjects:(NSArray<NSNumber *> *)excludedObjects
      filamentPresets:(NSDictionary<NSNumber *, NSString *> *)filamentPresets
           resources:(NSURL *)resources
                data:(NSURL *)data
              output:(NSURL *)output
             package:(NSURL *)package
            warnings:(NSArray<NSString *> **)warnings
               error:(NSError **)error {
    NSString *message = @"Deze build bevat de Orca-engine nog niet.";
#if PRINTLAN_ORCA
    using namespace Slic3r::Mobile;
    @synchronized(self) {
        try {
            set_directories(resources.fileSystemRepresentation, data.fileSystemRepresentation);
            Session session;
            openPlate(session, project, plateIndex, geometryProfile);
            if (excludedObjects.count > 0) excludeObjects(session, printParts(session), excludedObjects);
            for (NSNumber *slot in filamentPresets) {
                if (!session.select_filament(slot.unsignedIntegerValue, filamentPresets[slot].UTF8String))
                    throw std::runtime_error("Orca kon het gekozen filamentprofiel niet laden.");
            }
            const auto mode = geometryProfile && placement == OrcaPlacementModeOriginal
                ? Session::PlacementMode::FitOnBed : nativePlacement(placement);
            if (!session.place_current_plate(mode).fits) {
                throw std::runtime_error("De onderdelen passen niet samen op de bouwplaat.");
            }

            const auto result = session.slice([&session](const Progress &) {
                constexpr size_t minimumHeadroom = 160 * 1024 * 1024;
                if (os_proc_available_memory() < minimumHeadroom) {
                    session.cancel_out_of_memory();
                }
            });
            if (result.outcome == SliceOutcome::Finished) {
                if (warnings) {
                    NSMutableOrderedSet<NSString *> *messages = [NSMutableOrderedSet orderedSet];
                    for (const auto& warning : result.warnings) {
                        NSString *text = [NSString stringWithUTF8String:warning.text.c_str()];
                        if (text.length > 0) [messages addObject:text];
                    }
                    *warnings = messages.array;
                }
                const auto gcode = session.export_gcode(output.fileSystemRepresentation);
                if (package) session.export_bambu_package(package.fileSystemRepresentation, gcode);
                return YES;
            }
            if (result.outcome == SliceOutcome::OutOfMemory) {
                message = @"De iPhone heeft onvoldoende vrij geheugen voor deze bouwplaat.";
            } else if (!result.error.empty()) {
                message = [NSString stringWithUTF8String:result.error.c_str()] ?: message;
            } else {
                message = @"Orca kon de bouwplaat niet slicen.";
            }
        } catch (const std::exception &exception) {
            message = [NSString stringWithUTF8String:exception.what()] ?: @"Orca kon het bestand niet verwerken.";
        } catch (...) {
            message = @"Orca kon het bestand niet verwerken.";
        }
    }
#endif
    if (error) {
        *error = [NSError errorWithDomain:@"PrintLAN.Orca" code:1
                               userInfo:@{NSLocalizedDescriptionKey: message}];
    }
    return NO;
}

@end
