// Which pairs of key events does macOS take for "double space means full stop"? Murmur types text
// as key events of up to 20 characters. Asks AppKit's own (private) test, in this process only:
// posts nothing, types nothing.   clang -framework AppKit probe.m -o probe && ./probe
#import <AppKit/AppKit.h>
#import <objc/message.h>

static NSEvent *key(NSString *text, double at) {
    return [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:at windowNumber:0 context:nil
                          characters:text charactersIgnoringModifiers:text isARepeat:NO keyCode:0];
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSLog(@"setting on: %d", NSSpellChecker.isAutomaticPeriodSubstitutionEnabled);
        SEL test = NSSelectorFromString(@"_shouldRecognizeDoubleSpaceForKeyDownEvent:andKeyDownEvent:");
        for (id target in @[NSSpellChecker.sharedSpellChecker, NSSpellChecker.class]) {
            if (![target respondsToSelector:test]) continue;
            BOOL (*ask)(id, SEL, NSEvent *, NSEvent *) = (void *)objc_msgSend;
            NSArray *pairs = @[@[@" ", @" "], @[@" and then the second", @" chunk of twenty let"], @[@" and then the second ", @"chunk of twenty lett"],
                               @[@"and then the second", @" chunk of twenty let"], @[@" next word", @"s"], @[@" next", @" word"]];
            for (NSArray *p in pairs)
                for (NSNumber *gap in @[@0.005, @0.2, @0.4, @0.8])
                    printf("%-24s then %-24s after %.3f s: %s\n", [p[0] UTF8String], [p[1] UTF8String], gap.doubleValue,
                           ask(target, test, key(p[0], 100), key(p[1], 100 + gap.doubleValue)) ? "DOUBLE SPACE" : "-");
            return 0;
        }
        puts("AppKit has no such test on this macOS");
        return 1;
    }
}
