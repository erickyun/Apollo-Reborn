#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>

#import "ApolloNotificationBackend.h"
#import "ApolloAccountCredentials.h"
#import "UserDefaultConstants.h"

// Only the unrelated account/Bark inputs are stubbed. The executable compiles
// the real configuration getters and request rewrite from the feature module.
NSString *sRedditClientId = @"";
NSString *sRedditClientSecret = @"";
NSString *sRedirectURI = @"";
NSString *sUserAgent = @"";
static BOOL sTestBarkActive = NO;
static NSString *sTestPinnedToken = nil;
BOOL ApolloBarkModeActive(void) { return sTestBarkActive; }
NSString *ApolloBarkPinnedDeviceTokenHex(void) { return sTestPinnedToken; }
NSURL *ApolloBarkEffectivePushURL(void) { return [NSURL URLWithString:@"https://bark.example/test"]; }
ApolloAccountCredentialEntry *ApolloAccountCredentialsFor(__unused NSString *username) { return nil; }

static NSUserDefaults *sTestDefaults;
static NSString *sTestDomain;

static id TestStandardUserDefaults(__unused id self, __unused SEL selector) {
    return sTestDefaults;
}

static void Require(BOOL condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "notification_backend_tests: %s\n", message);
        abort();
    }
}

static NSDictionary *Configuration(NSUInteger generation) {
    return @{
        UDKeyNotificationBackendURL: [NSString stringWithFormat:@" https://backend-%lu.example:8443/// \n", (unsigned long)generation],
        UDKeyNotificationBackendRegistrationToken: [NSString stringWithFormat:@" token-%lu \n", (unsigned long)generation],
    };
}

static void SetConfiguration(NSDictionary *configuration) {
    [sTestDefaults setPersistentDomain:configuration forName:sTestDomain];
    // Exercise the old invalidation trigger even on hosts that coalesce their
    // defaults notifications. This may run alongside every request worker.
    [[NSNotificationCenter defaultCenter] postNotificationName:NSUserDefaultsDidChangeNotification object:sTestDefaults];
}

static NSMutableURLRequest *RegistrationRequest(void) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://apollonotifications.com/v1/live_activities?existing=1"]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [@"original body" dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"preserved" forHTTPHeaderField:@"X-Existing"];
    return request;
}

static void CheckRewrittenRequest(NSURLRequest *rewritten, NSURLRequest *original) {
    Require(rewritten != nil, "a configured legacy backend must be rewritten");
    NSString *host = rewritten.URL.host;
    Require([host hasPrefix:@"backend-"] && [host hasSuffix:@".example"], "unexpected rewritten host");
    NSString *generation = [[host componentsSeparatedByString:@"."][0] substringFromIndex:@"backend-".length];
    NSString *expectedToken = [@"token-" stringByAppendingString:generation];
    Require([[rewritten valueForHTTPHeaderField:@"X-Registration-Token"] isEqualToString:expectedToken], "backend and token must come from the same defaults snapshot");
    Require([rewritten.URL.scheme isEqualToString:@"https"] && rewritten.URL.port.integerValue == 8443, "backend scheme and port must be applied");
    Require([rewritten.URL.path isEqualToString:original.URL.path] && [rewritten.URL.query isEqualToString:original.URL.query], "rewrite must preserve path and query");
    Require([rewritten.HTTPMethod isEqualToString:original.HTTPMethod] && [rewritten.HTTPBody isEqualToData:original.HTTPBody], "rewrite must preserve method and body");
    Require([[rewritten valueForHTTPHeaderField:@"X-Existing"] isEqualToString:@"preserved"], "rewrite must preserve unrelated headers");
}

static void TestSettingsChangesAndRetainedValues(void) {
    SetConfiguration(Configuration(1));
    NSURL *heldURL = ApolloNotificationBackendBaseURL();
    NSString *heldToken = ApolloNotificationBackendRegistrationToken();
    Require(ApolloIsNotificationBackendConfigured(), "valid backend should be configured");
    Require([heldURL.absoluteString isEqualToString:@"https://backend-1.example:8443"], "base URL whitespace and trailing slashes must be trimmed");
    Require([heldToken isEqualToString:@"token-1"], "token whitespace must be trimmed");

    SetConfiguration(Configuration(2));
    NSMutableURLRequest *request = RegistrationRequest();
    CheckRewrittenRequest(ApolloRewriteRequestForNotificationBackend(request), request);
    Require([ApolloNotificationBackendBaseURL().host isEqualToString:@"backend-2.example"], "getters must see settings changes immediately");
    Require([ApolloNotificationBackendRegistrationToken() isEqualToString:@"token-2"], "token getter must see settings changes immediately");
    Require([[NSURLComponents componentsWithURL:heldURL resolvingAgainstBaseURL:NO].host isEqualToString:@"backend-1.example"] && [heldToken isEqualToString:@"token-1"], "previously returned values must survive later settings changes");
    Require([request.URL.host isEqualToString:@"apollonotifications.com"] && [request valueForHTTPHeaderField:@"X-Registration-Token"] == nil, "rewrite must leave the original request unchanged");

    SetConfiguration(@{});
    Require(!ApolloIsNotificationBackendConfigured() && ApolloNotificationBackendBaseURL() == nil, "removed backend must disable rewriting immediately");
    Require(ApolloRewriteRequestForNotificationBackend(request) == nil && ApolloNotificationBackendRegistrationToken() == nil, "removed configuration must not leave stale values");

    for (id invalid in @[@"file:///tmp/backend", @"https://", @"   /  ", @[@"https://invalid.example"]]) {
        SetConfiguration(@{UDKeyNotificationBackendURL: invalid});
        Require(!ApolloIsNotificationBackendConfigured(), "invalid backend should be rejected");
    }
}

static void TestLiveActivityAvatarOptIn(void) {
    NSMutableDictionary *configuration = [Configuration(1) mutableCopy];
    NSMutableURLRequest *request = RegistrationRequest();

    // Show User Profile Pictures unset/off: the registration says so
    // explicitly, so a re-registration after turning it off clears the flag.
    SetConfiguration(configuration);
    NSURLRequest *rewritten = ApolloRewriteRequestForNotificationBackend(request);
    CheckRewrittenRequest(rewritten, request);
    Require([[rewritten valueForHTTPHeaderField:@"X-Apollo-Live-Activity-Avatars"] isEqualToString:@"0"], "avatars must be opted out while Show User Profile Pictures is off");

    configuration[UDKeyShowUserAvatars] = @YES;
    SetConfiguration(configuration);
    rewritten = ApolloRewriteRequestForNotificationBackend(request);
    CheckRewrittenRequest(rewritten, request);
    Require([[rewritten valueForHTTPHeaderField:@"X-Apollo-Live-Activity-Avatars"] isEqualToString:@"1"], "avatars must be opted in while Show User Profile Pictures is on");

    // Only the Live Activity registration carries the flag.
    NSMutableURLRequest *device = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://apollonotifications.com/v1/device"]];
    device.HTTPMethod = @"POST";
    Require([ApolloRewriteRequestForNotificationBackend(device) valueForHTTPHeaderField:@"X-Apollo-Live-Activity-Avatars"] == nil, "other endpoints must not carry the avatar flag");
}

static NSMutableURLRequest *DeviceRequest(NSString *url, NSString *method) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    r.HTTPMethod = method;
    return r;
}

static void TestWatcherWriteResponses(void) {
    SetConfiguration(Configuration(1));
    NSString *base = @"https://apollonotifications.com/v1/device/test/account/user/";
    for (NSArray *route in @[@[@"POST", @"watchers"], @[@"POST", @"watcher"],
                              @[@"PATCH", @"watcher/7"], @[@"PUT", @"watcher/7"]]) {
        NSMutableURLRequest *request = DeviceRequest([base stringByAppendingString:route[1]], route[0]);
        for (NSString *keyword in @[@"Official Teaser", @"Official Teaser, Season Teaser", @"  ReGeX:(A, B)\\b  "]) {
            request.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"type": @"subreddit",
                @"criteria": @{@"keyword": keyword}} options:0 error:NULL];
            NSURLRequest *sent = ApolloRewriteRequestForNotificationBackend(request);
            Require([sent.HTTPBody isEqualToData:request.HTTPBody], "watcher JSON must survive create/edit verbatim");
            NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:sent.URL statusCode:422
                HTTPVersion:@"HTTP/1.1" headerFields:@{@"x-apollo-error": @"test rejection"}];
            NSString *reason = ApolloWatcherResponseError(sent, response).localizedDescription;
            Require([keyword hasPrefix:@"  ReGeX:"] ? [reason isEqual:@"test rejection"] : reason == nil,
                "only regex watcher writes use the backend reason");
        }
    }
}

static void TestBarkDeviceProtection(void) {
    SetConfiguration(Configuration(1));
    sTestBarkActive = YES;
    sTestPinnedToken = [@"a" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0];
    NSMutableURLRequest *legacyDelete = DeviceRequest(@"https://apollonotifications.com/v1/device/old", @"DELETE");
    NSMutableURLRequest *customDelete = DeviceRequest(@"https://backend-1.example:8443/v1/device/old", @"DELETE");
    NSMutableURLRequest *otherDelete = DeviceRequest(@"https://other.example/v1/device/old", @"DELETE");
    NSMutableURLRequest *watcherDelete = DeviceRequest(@"https://apollonotifications.com/v1/device/old/account/user/watcher/7", @"DELETE");
    Require(ApolloShouldProtectBarkDeviceDelete(legacyDelete), "legacy device delete must be blocked");
    Require(ApolloShouldProtectBarkDeviceDelete(customDelete), "direct device delete must be blocked");
    Require(!ApolloShouldProtectBarkDeviceDelete(otherDelete), "unrelated hosts must be unaffected");
    Require(!ApolloShouldProtectBarkDeviceDelete(watcherDelete), "individual watcher delete must remain possible");
    NSURLRequest *get = DeviceRequest(@"https://apollonotifications.com/v1/device/old/account/user/watchers", @"GET");
    NSString *expected = [NSString stringWithFormat:@"/v1/device/%@/account/user/watchers", sTestPinnedToken];
    Require([ApolloRewriteRequestForNotificationBackend(get).URL.path isEqualToString:expected], "watcher route must use verified identity");
    Require([ApolloRewriteRequestForNotificationBackend(legacyDelete).URL.path isEqualToString:legacyDelete.URL.path], "device delete must never be redirected to the pin");

    NSMutableURLRequest *registration = DeviceRequest(@"https://apollonotifications.com/v1/device", @"POST");
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"apnsToken":@"old", @"sandbox":@NO} options:0 error:NULL];
    NSData *patched = ApolloBarkPinnedRegistrationData(registration, data);
    NSDictionary *body = [NSJSONSerialization JSONObjectWithData:patched options:0 error:NULL];
    Require([body[@"apnsToken"] isEqual:sTestPinnedToken] && [body[@"sandbox"] isEqual:@NO], "upload body must pin device identity without changing other fields");
    registration.HTTPBody = data;
    NSURLRequest *rewritten = ApolloRewriteRequestForNotificationBackend(registration);
    NSDictionary *augmented = [NSJSONSerialization JSONObjectWithData:rewritten.HTTPBody options:0 error:NULL];
    Require([augmented[@"apnsToken"] isEqual:sTestPinnedToken] && [augmented[@"transport"] isEqual:@"bark"], "inline registration must pin identity and preserve Bark transport");
    Require(ApolloBarkPinnedRegistrationData(otherDelete, data) == nil, "unrelated request bodies must not be touched");

    sTestBarkActive = NO;
    sTestPinnedToken = nil;
    Require(!ApolloShouldProtectBarkDeviceDelete(legacyDelete), "non-Bark device deletion must remain unchanged");
    Require([ApolloRewriteRequestForNotificationBackend(get).URL.path isEqualToString:get.URL.path], "non-Bark identity must remain unchanged");
}

static void TestConcurrentSettingsAndRewrites(void) {
    SetConfiguration(Configuration(1));
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    dispatch_group_t group = dispatch_group_create();
    dispatch_semaphore_t start = dispatch_semaphore_create(0);
    // A writer replaces URL and token together while six request workers read,
    // retain, and bridge their values. Tests both lifetime and paired snapshots.
    dispatch_group_async(group, queue, ^{
        dispatch_semaphore_wait(start, DISPATCH_TIME_FOREVER);
        for (NSUInteger iteration = 0; iteration < 3000; iteration++) {
            @autoreleasepool {
                SetConfiguration(Configuration(iteration + 2));
            }
        }
    });
    for (NSUInteger worker = 0; worker < 6; worker++) {
        dispatch_group_async(group, queue, ^{
            dispatch_semaphore_wait(start, DISPATCH_TIME_FOREVER);
            for (NSUInteger iteration = 0; iteration < 2000; iteration++) {
                @autoreleasepool {
                    NSURL *heldURL = ApolloNotificationBackendBaseURL();
                    NSString *heldToken = ApolloNotificationBackendRegistrationToken();
                    NSMutableURLRequest *request = RegistrationRequest();
                    CheckRewrittenRequest(ApolloRewriteRequestForNotificationBackend(request), request);
                    if (iteration % 100 == 0) usleep(100);
                    Require([NSURLComponents componentsWithURL:heldURL resolvingAgainstBaseURL:NO].host.length > 0 && heldToken.length > 0, "retained values must remain usable across concurrent replacement");
                }
            }
        });
    }
    for (NSUInteger worker = 0; worker < 7; worker++) dispatch_semaphore_signal(start);
    Require(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)) == 0, "concurrent configuration stress timed out");
}

int main(void) {
    @autoreleasepool {
        sTestDomain = [@"app.apolloreborn.notification-backend-tests." stringByAppendingString:NSUUID.UUID.UUIDString];
        sTestDefaults = [[NSUserDefaults alloc] initWithSuiteName:sTestDomain];
        Method standardDefaults = class_getClassMethod(NSUserDefaults.class, @selector(standardUserDefaults));
        IMP originalDefaults = method_setImplementation(standardDefaults, (IMP)TestStandardUserDefaults);
        TestSettingsChangesAndRetainedValues();
        TestLiveActivityAvatarOptIn();
        TestBarkDeviceProtection();
        TestWatcherWriteResponses();
        TestConcurrentSettingsAndRewrites();
        method_setImplementation(standardDefaults, originalDefaults);
        [sTestDefaults removePersistentDomainForName:sTestDomain];
        puts("notification_backend_tests: settings/lifetime checks and 12,000 concurrent rewrites passed");
    }
    return 0;
}
