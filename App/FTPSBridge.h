#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FTPSBridge : NSObject

@property(class, nonatomic, readonly, getter=isAvailable) BOOL available;

+ (BOOL)verifyPrinterChain:(NSArray<NSData *> *)chain
                    serial:(NSString *)serial
                        ca:(NSURL *)ca
    NS_SWIFT_NAME(verifyPrinter(chain:serial:ca:));

+ (BOOL)downloadPath:(NSString *)path
                 to:(NSURL *)file
               host:(NSString *)host
             serial:(NSString *)serial
               code:(NSString *)code
                 ca:(NSURL *)ca
           maximumBytes:(int64_t)maximumBytes
           progress:(NSProgress *)progress
              error:(NSError **)error
    NS_SWIFT_NAME(download(path:to:host:serial:code:ca:maximumBytes:progress:));

+ (BOOL)listDirectory:(NSString *)path
                   to:(NSURL *)file
                 host:(NSString *)host
               serial:(NSString *)serial
                 code:(NSString *)code
                   ca:(NSURL *)ca
             progress:(NSProgress *)progress
                error:(NSError **)error
    NS_SWIFT_NAME(list(directory:to:host:serial:code:ca:progress:));

+ (BOOL)uploadFile:(NSURL *)file
              name:(NSString *)name
              host:(NSString *)host
            serial:(NSString *)serial
              code:(NSString *)code
                ca:(NSURL *)ca
          progress:(NSProgress *)progress
             error:(NSError **)error
    NS_SWIFT_NAME(upload(file:name:host:serial:code:ca:progress:));

@end

NS_ASSUME_NONNULL_END
