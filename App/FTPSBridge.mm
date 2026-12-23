#import "FTPSBridge.h"

#if PRINTLAN_FTPS
#include <curl/curl.h>
#include <mbedtls/oid.h>
#include <mbedtls/x509_crt.h>
#include <cstdio>

static int uploadProgress(void *context, curl_off_t, curl_off_t, curl_off_t total, curl_off_t sent) {
    NSProgress *progress = (__bridge NSProgress *)context;
    if (progress.cancelled) return 1;
    if (total > 0) {
        progress.totalUnitCount = total;
        progress.completedUnitCount = sent;
    }
    return 0;
}

static CURLcode initializeCurl() {
    static CURLcode initialization;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ initialization = curl_global_init(CURL_GLOBAL_DEFAULT); });
    return initialization;
}

static curl_slist *configureTransfer(CURL *transfer, NSString *path, NSString *host, NSString *serial,
                                     NSString *code, NSURL *ca) {
    NSString *destination = [host containsString:@":"] ? [NSString stringWithFormat:@"[%@]", host] : host;
    NSString *target = [NSString stringWithFormat:@"ftps://%@:990/%@", serial, path];
    NSString *route = [NSString stringWithFormat:@"%@:990:%@:990", serial, destination];
    curl_slist *routes = curl_slist_append(nullptr, route.UTF8String);
    curl_easy_setopt(transfer, CURLOPT_URL, target.UTF8String);
    curl_easy_setopt(transfer, CURLOPT_CONNECT_TO, routes);
    curl_easy_setopt(transfer, CURLOPT_PROTOCOLS_STR, "ftps");
    curl_easy_setopt(transfer, CURLOPT_PROXY, "");
    curl_easy_setopt(transfer, CURLOPT_USERNAME, "bblp");
    curl_easy_setopt(transfer, CURLOPT_PASSWORD, code.UTF8String);
    curl_easy_setopt(transfer, CURLOPT_CAINFO, ca.fileSystemRepresentation);
    curl_easy_setopt(transfer, CURLOPT_SSL_VERIFYPEER, 1L);
    curl_easy_setopt(transfer, CURLOPT_SSL_VERIFYHOST, 2L);
    // The X2D FTPS daemon negotiates TLS 1.2. Mbed TLS fails its handshake if
    // the client also advertises TLS 1.3. Keep the same policy for both FTP sockets.
    curl_easy_setopt(transfer, CURLOPT_SSLVERSION,
                     (long)(CURL_SSLVERSION_TLSv1_2 | CURL_SSLVERSION_MAX_TLSv1_2));
    curl_easy_setopt(transfer, CURLOPT_USE_SSL, CURLUSESSL_ALL);
    curl_easy_setopt(transfer, CURLOPT_SSL_SESSIONID_CACHE, 1L);
    curl_easy_setopt(transfer, CURLOPT_FTP_SKIP_PASV_IP, 1L);
    curl_easy_setopt(transfer, CURLOPT_NOSIGNAL, 1L);
    return routes;
}
#endif

@implementation FTPSBridge

+ (BOOL)isAvailable {
#if PRINTLAN_FTPS
    return YES;
#else
    return NO;
#endif
}

+ (BOOL)verifyPrinterChain:(NSArray<NSData *> *)chain
                    serial:(NSString *)serial
                        ca:(NSURL *)ca {
#if PRINTLAN_FTPS
    if (chain.count == 0 || chain.count > 16 || serial.length == 0) return NO;
    mbedtls_x509_crt peer;
    mbedtls_x509_crt anchors;
    mbedtls_x509_crt_init(&peer);
    mbedtls_x509_crt_init(&anchors);

    int result = mbedtls_x509_crt_parse_file(&anchors, ca.fileSystemRepresentation);
    for (NSData *certificate in chain) {
        if (result != 0) break;
        result = mbedtls_x509_crt_parse_der(&peer,
            static_cast<const unsigned char *>(certificate.bytes), certificate.length);
    }

    uint32_t flags = 0;
    BOOL verified = result == 0 &&
        mbedtls_x509_crt_verify(&peer, &anchors, nullptr, serial.UTF8String, &flags, nullptr, nullptr) == 0 &&
        flags == 0 &&
        mbedtls_x509_crt_check_key_usage(&peer, MBEDTLS_X509_KU_DIGITAL_SIGNATURE) == 0 &&
        mbedtls_x509_crt_check_extended_key_usage(&peer, MBEDTLS_OID_SERVER_AUTH,
                                                  MBEDTLS_OID_SIZE(MBEDTLS_OID_SERVER_AUTH)) == 0;
    mbedtls_x509_crt_free(&anchors);
    mbedtls_x509_crt_free(&peer);
    return verified;
#else
    return NO;
#endif
}

+ (BOOL)downloadPath:(NSString *)path
                 to:(NSURL *)file
               host:(NSString *)host
             serial:(NSString *)serial
               code:(NSString *)code
                 ca:(NSURL *)ca
           progress:(NSProgress *)progress
              error:(NSError **)error {
    return [self fetchPath:path listing:NO to:file host:host serial:serial code:code ca:ca progress:progress error:error];
}

+ (BOOL)listDirectory:(NSString *)path
                   to:(NSURL *)file
                 host:(NSString *)host
               serial:(NSString *)serial
                 code:(NSString *)code
                   ca:(NSURL *)ca
             progress:(NSProgress *)progress
                error:(NSError **)error {
    return [self fetchPath:path listing:YES to:file host:host serial:serial code:code ca:ca progress:progress error:error];
}

+ (BOOL)fetchPath:(NSString *)path
          listing:(BOOL)listing
               to:(NSURL *)file
             host:(NSString *)host
           serial:(NSString *)serial
             code:(NSString *)code
               ca:(NSURL *)ca
         progress:(NSProgress *)progress
            error:(NSError **)error {
    NSInteger failureCode = 2;
#if PRINTLAN_FTPS
    NSURLComponents *parts = [[NSURLComponents alloc] init];
    parts.path = path;
    FILE *output = fopen(file.fileSystemRepresentation, "wb");
    CURL *transfer = output && initializeCurl() == CURLE_OK ? curl_easy_init() : nullptr;
    if (transfer) {
        curl_slist *routes = configureTransfer(transfer, parts.percentEncodedPath, host, serial, code, ca);
        curl_easy_setopt(transfer, CURLOPT_CONNECTTIMEOUT, 5L);
        curl_easy_setopt(transfer, CURLOPT_TIMEOUT, 20L);
        if (listing) curl_easy_setopt(transfer, CURLOPT_DIRLISTONLY, 1L);
        const curl_off_t limit = listing ? 1024 * 1024 : 128 * 1024 * 1024;
        curl_easy_setopt(transfer, CURLOPT_MAXFILESIZE_LARGE, limit);
        curl_easy_setopt(transfer, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt(transfer, CURLOPT_XFERINFOFUNCTION, +[](void *context, curl_off_t, curl_off_t received,
                                                                 curl_off_t, curl_off_t) -> int {
            NSProgress *progress = (__bridge NSProgress *)context;
            return progress.cancelled || received > progress.totalUnitCount;
        });
        progress.totalUnitCount = limit;
        curl_easy_setopt(transfer, CURLOPT_XFERINFODATA, (__bridge void *)progress);
        curl_easy_setopt(transfer, CURLOPT_WRITEDATA, output);
        CURLcode result = routes ? curl_easy_perform(transfer) : CURLE_OUT_OF_MEMORY;
        failureCode = result == CURLE_OK ? CURLE_WRITE_ERROR : result;
        curl_easy_cleanup(transfer);
        curl_slist_free_all(routes);
        if (fclose(output) == 0 && result == CURLE_OK) return YES;
    } else if (output) {
        fclose(output);
    }
#endif
    if (error) *error = [NSError errorWithDomain:@"PrintLAN.FTPS" code:failureCode userInfo:nil];
    return NO;
}

+ (BOOL)uploadFile:(NSURL *)file
              name:(NSString *)name
              host:(NSString *)host
            serial:(NSString *)serial
              code:(NSString *)code
                ca:(NSURL *)ca
          progress:(NSProgress *)progress
             error:(NSError **)error {
    NSString *message = @"Deze build bevat de FTPS-transportbibliotheek niet.";
#if PRINTLAN_FTPS
    NSNumber *size = nil;
    [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    FILE *input = size.longLongValue > 0 ? fopen(file.fileSystemRepresentation, "rb") : nullptr;
    CURL *transfer = initializeCurl() == CURLE_OK && input ? curl_easy_init() : nullptr;
    if (transfer) {
        curl_slist *routes = configureTransfer(transfer, name, host, serial, code, ca);
        curl_easy_setopt(transfer, CURLOPT_CONNECTTIMEOUT, 12L);
        curl_easy_setopt(transfer, CURLOPT_LOW_SPEED_LIMIT, 128L);
        curl_easy_setopt(transfer, CURLOPT_LOW_SPEED_TIME, 20L);
        curl_easy_setopt(transfer, CURLOPT_TIMEOUT, 240L);
        curl_easy_setopt(transfer, CURLOPT_NOSIGNAL, 1L);
        curl_easy_setopt(transfer, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt(transfer, CURLOPT_XFERINFOFUNCTION, uploadProgress);
        curl_easy_setopt(transfer, CURLOPT_XFERINFODATA, (__bridge void *)progress);

        curl_easy_setopt(transfer, CURLOPT_UPLOAD, 1L);
        curl_easy_setopt(transfer, CURLOPT_READDATA, input);
        curl_easy_setopt(transfer, CURLOPT_INFILESIZE_LARGE, (curl_off_t)size.longLongValue);
        CURLcode status = routes ? curl_easy_perform(transfer) : CURLE_OUT_OF_MEMORY;

        curl_off_t uploaded = -1;
        if (status == CURLE_OK) {
            curl_easy_getinfo(transfer, CURLINFO_SIZE_UPLOAD_T, &uploaded);
            curl_easy_setopt(transfer, CURLOPT_UPLOAD, 0L);
            curl_easy_setopt(transfer, CURLOPT_NOBODY, 1L);
            status = curl_easy_perform(transfer);
        }

        curl_off_t remoteSize = -1;
        if (status == CURLE_OK) curl_easy_getinfo(transfer, CURLINFO_CONTENT_LENGTH_DOWNLOAD_T, &remoteSize);
        curl_easy_cleanup(transfer);
        curl_slist_free_all(routes);
        fclose(input);

        if (status == CURLE_OK && uploaded == size.longLongValue && remoteSize == size.longLongValue)
            return YES;
        if (status == CURLE_ABORTED_BY_CALLBACK && progress.cancelled)
            message = @"De upload is geannuleerd.";
        else if (status == CURLE_PEER_FAILED_VERIFICATION || status == CURLE_SSL_CACERT_BADFILE)
            message = @"De identiteit van de FTPS-printer kon niet worden gecontroleerd.";
        else if (status == CURLE_OK)
            message = @"De printer meldde een andere bestandsgrootte na de upload.";
        else
            message = [NSString stringWithFormat:@"FTPS-upload of bestandscontrole mislukt (%d).", (int)status];
    } else {
        if (input) fclose(input);
        message = @"Het lokale printbestand kon niet worden geopend voor upload.";
    }
#endif
    if (error) *error = [NSError errorWithDomain:@"PrintLAN.FTPS" code:1
                                       userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

@end
