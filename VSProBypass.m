//
//  VSProBypass.m
//  Dylib nho de giu Pro / QR Multi-Layer hoat dong khi Video Star bi doi Bundle ID.
//
//  Y tuong: khong dung toi logic cua bat ky dylib Pro nao.
//  Chi sua "moi truong" ma app doc de nhan dien ban sua doi:
//    1. -[NSBundle bundleIdentifier] cho mainBundle -> tra ve "com.frontierdesign.videostar"
//    2. -[NSUserDefaults initWithSuiteName:] voi suite "group.*" -> fallback standardUserDefaults
//       (khi resign mat App Group entitlement)
//    3. +[NSJSONSerialization dataWithJSONObject:options:error:] -> bo cac co _fc/_uc/_zr/_sv
//       khoi body request (qrProcess va cac request khac) truoc khi gui server
//    4. +[VSNetworking qrPath] -> luon NO (di duong QR binh thuong, khong bi ep qua server)
//    5. -/ +[VSNetworking qrProcess:completion:] -> chi ghi log body de debug
//
//  Log: NSLog (Console / idevicesyslog) + file Documents/VSProBypass.log
//
//  Build: -fno-objc-arc
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#import <time.h>
#import <stdio.h>
#import <stdarg.h>

#pragma mark - Config

static NSString * const kVSCOriginalBundleID = @"com.frontierdesign.videostar";
static NSString * const kVSCLogTag          = @"[VSProBypass]";
static NSString * const kVSCTamperKeys[4]   = { @"_fc", @"_uc", @"_zr", @"_sv" };

#pragma mark - Logging

static NSString *gVSCLogPath = nil;

static void VSCInitLogging(void)
{
    if (gVSCLogPath) return;

    @try {
        NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if ([dirs count] > 0) {
            NSString *p = [[dirs objectAtIndex:0] stringByAppendingPathComponent:@"VSProBypass.log"];
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:p error:NULL];
            if (attrs) {
                unsigned long long sz = [[attrs objectForKey:NSFileSize] unsignedLongLongValue];
                if (sz > (2ULL * 1024ULL * 1024ULL)) {
                    [[NSFileManager defaultManager] removeItemAtPath:p error:NULL];
                }
            }
            gVSCLogPath = [p retain];
        }
    } @catch (id exc) {
        gVSCLogPath = nil;
    }

    if (!gVSCLogPath) {
        gVSCLogPath = [@"/tmp/VSProBypass.log" retain];
    }
}

static void VSCLog(NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!msg) return;

    NSLog(@"%@ %@", kVSCLogTag, msg);

    if (gVSCLogPath) {
        FILE *fp = fopen([gVSCLogPath fileSystemRepresentation], "a");
        if (fp) {
            time_t now = time(NULL);
            struct tm tmv;
            localtime_r(&now, &tmv);
            char ts[32];
            strftime(ts, sizeof(ts), "%m-%d %H:%M:%S", &tmv);
            fprintf(fp, "[%s] [%d] %s\n", ts, (int)getpid(), [msg UTF8String]);
            fclose(fp);
        }
    }

    [msg release];
}

static NSString *VSCDescribeObject(id obj)
{
    if (!obj) return @"(nil)";

    if ([obj isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)obj;
        NSUInteger len = [s length];
        if (len > 100) {
            return [NSString stringWithFormat:@"\"%@...\"(len=%lu)",
                    [s substringToIndex:100], (unsigned long)len];
        }
        return [NSString stringWithFormat:@"\"%@\"", s];
    }
    if ([obj isKindOfClass:[NSData class]]) {
        return [NSString stringWithFormat:@"<NSData len=%lu>",
                (unsigned long)[(NSData *)obj length]];
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = (NSDictionary *)obj;
        NSMutableArray *parts = [NSMutableArray arrayWithCapacity:[d count]];
        for (id k in d) {
            id v = [d objectForKey:k];
            [parts addObject:[NSString stringWithFormat:@"%@=%@", k, VSCDescribeObject(v)]];
        }
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        return [NSString stringWithFormat:@"<NSArray count=%lu>",
                (unsigned long)[(NSArray *)obj count]];
    }
    return [obj description];
}

#pragma mark - Hook: -[NSBundle bundleIdentifier]

static NSString *(*gOrigBundleIdentifier)(id, SEL) = NULL;

static NSString *VSCHookBundleIdentifier(id self, SEL _cmd)
{
    NSString *real = gOrigBundleIdentifier ? gOrigBundleIdentifier(self, _cmd) : nil;

    if (self == [NSBundle mainBundle]) {
        if (![real isEqualToString:kVSCOriginalBundleID]) {
            static BOOL loggedOnce = NO;
            if (!loggedOnce) {
                loggedOnce = YES;
                VSCLog(@"[bundleIdentifier] mainBundle='%@' -> forced '%@'",
                       real ?: @"(nil)", kVSCOriginalBundleID);
            }
            return kVSCOriginalBundleID;
        }
    }
    return real;
}

#pragma mark - Hook: -[NSUserDefaults initWithSuiteName:]

static id (*gOrigInitWithSuiteName)(id, SEL, NSString *) = NULL;

static BOOL VSCDefaultsSuiteWritable(NSUserDefaults *d)
{
    if (!d) return NO;
    NSString *probeKey = @"__vsc_probe_key__";
    BOOL ok = NO;
    @try {
        [d setObject:@"1" forKey:probeKey];
        [d synchronize];
        id back = [d objectForKey:probeKey];
        [d removeObjectForKey:probeKey];
        [d synchronize];
        ok = (back != nil);
    } @catch (id e) {
        ok = NO;
    }
    return ok;
}

static id VSCHookInitWithSuiteName(id self, SEL _cmd, NSString *suiteName)
{
    id result = gOrigInitWithSuiteName ? gOrigInitWithSuiteName(self, _cmd, suiteName) : nil;
    BOOL isGroup = (suiteName != nil && [suiteName hasPrefix:@"group."]);
    if (!isGroup) return result;

    if (result == nil) {
        VSCLog(@"[AppGroup] initWithSuiteName:%@ -> nil, fallback standardUserDefaults", suiteName);
        // Theo quy uoc init, khi tra ve nil thi `self` da duoc giai phong -> khong release nua.
        return [[NSUserDefaults standardUserDefaults] retain];
    }

    if (!VSCDefaultsSuiteWritable((NSUserDefaults *)result)) {
        VSCLog(@"[AppGroup] suite %@ khong ghi duoc (mat entitlement) -> fallback standardUserDefaults", suiteName);
        [result release];
        return [[NSUserDefaults standardUserDefaults] retain];
    }

    VSCLog(@"[AppGroup] suite %@ OK", suiteName);
    return result;
}

#pragma mark - Hook: +[NSJSONSerialization dataWithJSONObject:options:error:]

static id (*gOrigDataWithJSONObject)(id, SEL, id, NSUInteger, NSError **) = NULL;
static int gVSCJSONStripLogCount = 0;

static id VSCHookDataWithJSONObject(id self, SEL _cmd, id obj, NSUInteger opts, NSError **error)
{
    if (obj && [obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        NSMutableArray *hits = nil;

        for (int i = 0; i < 4; i++) {
            NSString *key = kVSCTamperKeys[i];
            if ([dict objectForKey:key] != nil) {
                if (!hits) hits = [NSMutableArray arrayWithCapacity:2];
                [hits addObject:key];
            }
        }

        if (hits && [hits count] > 0) {
            if (gVSCJSONStripLogCount < 40) {
                gVSCJSONStripLogCount++;
                VSCLog(@"[JSON] strip %@ | body=%@", hits, VSCDescribeObject(dict));
            }
            NSMutableDictionary *clean = [[dict mutableCopy] autorelease];
            [clean removeObjectsForKeys:hits];
            return gOrigDataWithJSONObject(self, _cmd, clean, opts, error);
        }
    }

    return gOrigDataWithJSONObject(self, _cmd, obj, opts, error);
}

#pragma mark - Hook: +[VSNetworking qrPath] / qrProcess:completion:

static BOOL (*gOrigQRPath)(id, SEL) = NULL;

static BOOL VSCHookQRPath(id self, SEL _cmd)
{
    static BOOL once = NO;
    if (!once) {
        once = YES;
        BOOL orig = gOrigQRPath ? gOrigQRPath(self, _cmd) : NO;
        VSCLog(@"+[VSNetworking qrPath] original=%d -> forced NO", (int)orig);
    }
    return NO;
}

static void (*gOrigQRProcess)(id, SEL, id, id) = NULL;
static int gVSCQRProcessLogCount = 0;

static void VSCHookQRProcess(id self, SEL _cmd, id dict, id completion)
{
    if (gVSCQRProcessLogCount < 40) {
        gVSCQRProcessLogCount++;
        VSCLog(@"+[VSNetworking qrProcess:completion:] input=%@", VSCDescribeObject(dict));
    }
    gOrigQRProcess(self, _cmd, dict, completion);
}

#pragma mark - Hook installer

static BOOL gVSCHooksInstalled = NO;

static void VSCInstallHooks(void)
{
    if (gVSCHooksInstalled) return;
    gVSCHooksInstalled = YES;

    // 1) NSBundle bundleIdentifier
    Method mBid = class_getInstanceMethod([NSBundle class], @selector(bundleIdentifier));
    if (mBid) {
        gOrigBundleIdentifier = (NSString *(*)(id, SEL))method_getImplementation(mBid);
        method_setImplementation(mBid, (IMP)VSCHookBundleIdentifier);
        VSCLog(@"[hook] NSBundle.bundleIdentifier installed");
    } else {
        VSCLog(@"[hook] NSBundle.bundleIdentifier NOT FOUND");
    }

    // 2) NSUserDefaults initWithSuiteName:
    Method mSuite = class_getInstanceMethod([NSUserDefaults class], @selector(initWithSuiteName:));
    if (mSuite) {
        gOrigInitWithSuiteName = (id (*)(id, SEL, NSString *))method_getImplementation(mSuite);
        method_setImplementation(mSuite, (IMP)VSCHookInitWithSuiteName);
        VSCLog(@"[hook] NSUserDefaults.initWithSuiteName: installed");
    } else {
        VSCLog(@"[hook] NSUserDefaults.initWithSuiteName: NOT FOUND");
    }

    // 3) NSJSONSerialization dataWithJSONObject:options:error:
    Method mJson = class_getClassMethod([NSJSONSerialization class],
                                        @selector(dataWithJSONObject:options:error:));
    if (mJson) {
        gOrigDataWithJSONObject = (id (*)(id, SEL, id, NSUInteger, NSError **))method_getImplementation(mJson);
        method_setImplementation(mJson, (IMP)VSCHookDataWithJSONObject);
        VSCLog(@"[hook] NSJSONSerialization.dataWithJSONObject installed");
    } else {
        VSCLog(@"[hook] NSJSONSerialization.dataWithJSONObject NOT FOUND");
    }

    // 4) +[VSNetworking qrPath] & qrProcess:completion:
    Class vsNet = objc_getClass("_TtC10Video_Star12VSNetworking");
    if (!vsNet) vsNet = objc_getClass("VSNetworking");
    if (vsNet) {
        Method mPath = class_getClassMethod(vsNet, sel_registerName("qrPath"));
        if (mPath) {
            gOrigQRPath = (BOOL (*)(id, SEL))method_getImplementation(mPath);
            method_setImplementation(mPath, (IMP)VSCHookQRPath);
            VSCLog(@"[hook] VSNetworking.qrPath installed");
        } else {
            VSCLog(@"[hook] VSNetworking.qrPath NOT FOUND");
        }

        Method mProc = class_getClassMethod(vsNet, sel_registerName("qrProcess:completion:"));
        if (mProc) {
            gOrigQRProcess = (void (*)(id, SEL, id, id))method_getImplementation(mProc);
            method_setImplementation(mProc, (IMP)VSCHookQRProcess);
            VSCLog(@"[hook] VSNetworking.qrProcess:completion: installed");
        } else {
            VSCLog(@"[hook] VSNetworking.qrProcess:completion: NOT FOUND");
        }
    } else {
        VSCLog(@"[hook] Class VSNetworking NOT FOUND");
    }
}

#pragma mark - Entry

static void VSCEarlyInit(void)
{
    static BOOL started = NO;
    if (started) return;
    started = YES;

    @autoreleasepool {
        VSCInitLogging();
        VSCLog(@"=== VSProBypass loaded (pid=%d) ===", (int)getpid());

        VSCInstallHooks();

        NSString *realBid = nil;
        if (gOrigBundleIdentifier) {
            realBid = gOrigBundleIdentifier([NSBundle mainBundle], @selector(bundleIdentifier));
        }
        VSCLog(@"real bundleIdentifier = %@", realBid ?: @"(nil)");
        VSCLog(@"bundleIdentifier now  = %@", [[NSBundle mainBundle] bundleIdentifier]);
        VSCLog(@"=== hooks ready ===");
    }
}

@interface VSProBypassLoader : NSObject
@end
@implementation VSProBypassLoader
+ (void)load
{
    // +load chay som nhat co the (truoc constructor cua app)
    VSCEarlyInit();
}
@end

__attribute__((constructor))
static void VSProBypassConstructor(void)
{
    VSCEarlyInit();
}
