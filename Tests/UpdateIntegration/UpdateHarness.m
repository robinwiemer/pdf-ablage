#import <AppKit/AppKit.h>
#import <Sparkle/Sparkle.h>

@interface UpdateHarness : NSObject <NSApplicationDelegate, SPUUserDriver, SPUUpdaterDelegate>
@property SPUUpdater *updater;
@end

@implementation UpdateHarness
- (NSString *)expected { return [NSBundle.mainBundle objectForInfoDictionaryKey:@"QAExpectedResult"]; }
- (void)finish:(NSString *)result success:(BOOL)success {
    NSString *path = [NSBundle.mainBundle objectForInfoDictionaryKey:@"QAResultPath"];
    [result writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    fprintf(stdout, "%s\n", result.UTF8String); fflush(stdout);
    exit(success ? 0 : 1);
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    if (![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"de.robinwiemer.pdfablage.qa."]) { exit(2); }
    if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"] isEqualToString:@"2"]) {
        [self finish:@"INSTALLED_AND_RELAUNCHED" success:YES]; return;
    }
    self.updater = [[SPUUpdater alloc] initWithHostBundle:NSBundle.mainBundle applicationBundle:NSBundle.mainBundle userDriver:self delegate:self];
    self.updater.httpHeaders = nil;
    NSError *error;
    if (![self.updater startUpdater:&error]) { [self finish:error.description success:NO]; return; }
    [self.updater checkForUpdates];
}
- (void)updater:(SPUUpdater *)updater willDownloadUpdate:(SUAppcastItem *)item withRequest:(NSMutableURLRequest *)request {
    if ([request.URL.host isEqualToString:@"127.0.0.1"]) {
        [request setValue:@"Bearer synthetic-update-test" forHTTPHeaderField:@"Authorization"];
        [request setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];
    }
}
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply {
    reply([[SUUpdatePermissionResponse alloc] initWithAutomaticUpdateChecks:NO sendSystemProfile:NO]);
}
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation {}
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    fprintf(stdout, "UPDATE_FOUND\n"); fflush(stdout); reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error {}
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    acknowledgement(); [self finish:@"NO_UPDATE" success:[self.expected isEqualToString:@"no-update"]];
}
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))acknowledgement {
    acknowledgement();
    BOOL signatureError = NO;
    for (NSError *cause = error; cause != nil; cause = cause.userInfo[NSUnderlyingErrorKey]) {
        if ([cause.domain isEqualToString:SUSparkleErrorDomain] && (cause.code == SUSignatureError || cause.code == SUValidationError)) { signatureError = YES; }
    }
    BOOL rejected = [self.expected isEqualToString:@"reject"] && signatureError;
    [self finish:rejected ? @"REJECTED_SIGNATURE" : [NSString stringWithFormat:@"ERROR %@ %ld %@", error.domain, (long)error.code, error.description] success:rejected];
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation {}
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate {}
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { reply(SPUUserUpdateChoiceInstall); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry {}
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))acknowledgement { acknowledgement(); }
- (void)dismissUpdateInstallation {}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        UpdateHarness *delegate = [UpdateHarness new];
        app.delegate = delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
