// Replays finger paths with exact timing. XCTest's public drags cannot place
// a second touch inside a bounce, so this uses the event records beneath them.
#import <XCTest/XCTest.h>

@interface XCPointerEventPath : NSObject
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
@end
@interface XCSynthesizedEventRecord : NSObject
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(XCPointerEventPath *)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

@interface Record : XCTestCase
@end
@implementation Record

// A finger from `from` to `to`, resting `hold` before it lifts.
static double drag(XCSynthesizedEventRecord *r, double at, double from, double to, double seconds, double hold) {
    XCPointerEventPath *p = [[NSClassFromString(@"XCPointerEventPath") alloc]
        initForTouchAtPoint:CGPointMake(200, from) offset:at];
    // One move: XCTest fills in the samples. Moves placed closer together
    // than its own samples arrive in bursts with one timestamp.
    [p moveToPoint:CGPointMake(200, to) atOffset:at + seconds];
    double end = at + seconds + hold;
    if (hold > 0) [p moveToPoint:CGPointMake(200, to) atOffset:end - 0.004];
    [p liftUpAtOffset:end];
    [r addPointerEventPath:p];
    return end;
}

- (void)run:(NSString *)name env:(NSDictionary *)env wait:(double)wait
       path:(void (^)(XCSynthesizedEventRecord *))path {
    [self run:name env:env wait:wait path:path then:nil];
}

// `then` is a second gesture, sent as soon as the first is done. XCTest skips
// time with no finger down, so one record cannot hold both. The recording
// says when the second landed.
- (void)run:(NSString *)name env:(NSDictionary *)env wait:(double)wait
       path:(void (^)(XCSynthesizedEventRecord *))path
       then:(void (^)(XCSynthesizedEventRecord *))then {
    // Each of several simulators records its share.
    const char *only = getenv("ONLY");
    if (only && ![name containsString:@(only)]) return;
    static int index = 0;
    const char *shard = getenv("SHARD"), *shards = getenv("SHARDS");
    if (shard && shards && index++ % atoi(shards) != atoi(shard)) return;
    XCUIApplication *app = [XCUIApplication new];
    NSMutableDictionary *e = [env mutableCopy];
    e[@"NAME"] = name;
    app.launchEnvironment = e;
    [app launch];
    XCTAssert([app.staticTexts[@"ready"] waitForExistenceWithTimeout:10]);
    [NSThread sleepForTimeInterval:0.5];
    XCSynthesizedEventRecord *r = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc]
        initWithName:name interfaceOrientation:1];
    path(r);
    NSError *error = nil;
    XCSynthesizedEventRecord *second = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc]
        initWithName:name interfaceOrientation:1];
    if (then) then(second);
    XCTAssert([r synthesizeWithError:&error], @"%@", error);
    if (then) XCTAssert([second synthesizeWithError:&error], @"%@", error);
    [NSThread sleepForTimeInterval:wait];
    [XCUIDevice.sharedDevice pressButton:XCUIDeviceButtonHome];
    [NSThread sleepForTimeInterval:0.7];
}

- (void)testRecord {
    self.continueAfterFailure = YES;
    for (NSNumber *v in @[ @300, @600 ]) {
        double h = v.doubleValue, bottom = 100 + h - 10;
        NSString *s = v.stringValue;
        // A slow pull past the top as far as the viewport allows, held, then let go.
        [self run:[@"pull-" stringByAppendingString:s] env:@{ @"VIEWPORT" : s } wait:2
             path:^(id r) { drag(r, 0, 110, bottom, 2, 0.4); }];
        // The same from the far end of the content.
        [self run:[@"pull-end-" stringByAppendingString:s]
              env:@{ @"VIEWPORT" : s, @"OFFSET" : @(6000 - h).stringValue } wait:2
             path:^(id r) { drag(r, 0, bottom, 110, 2, 0.4); }];
        for (NSNumber *speed in @[ @1000, @3000 ]) {
            double d = MIN(h - 40, 240);
            // A fling that meets the top while moving fast.
            [self run:[NSString stringWithFormat:@"edge-%@-%@", s, speed]
                  env:@{ @"VIEWPORT" : s, @"OFFSET" : @"500" } wait:4
                 path:^(id r) { drag(r, 0, 120, 120 + d, d / speed.doubleValue, 0); }];
        }
    }
    for (NSNumber *speed in @[ @500, @1500, @3000 ])
        for (NSString *fast in @[ @"0", @"1" ])
            [self run:[NSString stringWithFormat:@"glide-%@-%@", speed, fast]
                  env:@{ @"CONTENT" : @"60000", @"OFFSET" : @"5000", @"FAST" : fast } wait:6
                 path:^(id r) { drag(r, 0, 500, 260, 240 / speed.doubleValue, 0); }];
    // Pulled and released, then caught during the return: pulled again, and
    // pushed back into the content.
    for (NSNumber *to in @[ @500, @120 ])
        [self run:[NSString stringWithFormat:@"catch-return-%@", to] env:@{} wait:2
             path:^(id r) { drag(r, 0, 150, 550, 0.6, 0.2); }
             then:^(id r) { drag(r, 0, 250, to.doubleValue, 0.6, 0.3); }];
    // Caught in the bounce that a fling caused.
    for (NSNumber *from in @[ @300, @700 ])
        [self run:[NSString stringWithFormat:@"catch-bounce-%@", from] env:@{ @"OFFSET" : from.stringValue }
             wait:2
             path:^(id r) { drag(r, 0, 120, 360, 0.08, 0); }
             then:^(id r) { drag(r, 0, 200, 500, 0.6, 0.3); }];
    // Pulled, then pushed back past the edge without lifting.
    [self run:@"reverse" env:@{} wait:2 path:^(id r) {
        XCPointerEventPath *p = [[NSClassFromString(@"XCPointerEventPath") alloc]
            initForTouchAtPoint:CGPointMake(200, 150) offset:0];
        [p moveToPoint:CGPointMake(200, 550) atOffset:1];
        [p moveToPoint:CGPointMake(200, 100) atOffset:2];
        [p moveToPoint:CGPointMake(200, 100) atOffset:2.3];
        [p liftUpAtOffset:2.304];
        [r addPointerEventPath:p];
    }];
    // Content shorter than its viewport that bounces anyway.
    [self run:@"short" env:@{ @"CONTENT" : @"200", @"ALWAYS" : @"1" } wait:2
         path:^(id r) { drag(r, 0, 150, 550, 1, 0.3); }];
}
@end
