// Подгружается в dmengine тестов через DYLD_INSERT_LIBRARIES (инструмент FUN test/run):
// движок при старте активирует свое окно и отбирает фокус у того, где работает человек.
// Здесь активация NSApplication отключена: окно появляется, но фокус остается на месте.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static void no_op(id self, SEL _cmd) {}
static void no_op_bool(id self, SEL _cmd, BOOL flag) {}

__attribute__((constructor)) static void disable_activation(void) {
	Class app = [NSApplication class];
	Method m = class_getInstanceMethod(app, @selector(activateIgnoringOtherApps:));
	if (m) method_setImplementation(m, (IMP)no_op_bool);
	m = class_getInstanceMethod(app, NSSelectorFromString(@"activate"));
	if (m) method_setImplementation(m, (IMP)no_op);
}
