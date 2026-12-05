// Reads a Switch 2 Joy-Con's battery over USB on the Mac.
// 1. Opens the vendor bulk interface (interface 1) and sends SDL's USB start sequence
//    (SDL_hidapi_switch2.c, HIDAPI_DriverSwitch2_InitUSB).
// 2. Reads HID input report 0x05 and decodes the battery fields. Over USB the report id is byte 0,
//    so every field sits one byte later than over Bluetooth: voltage u16 LE at 0x20, charge byte 0x22.
#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOUSBHost/IOUSBHost.h>

static const double kCurve[][2] = {
    {4200, 100}, {4150, 95}, {4110, 90}, {4080, 85}, {4020, 80}, {3980, 75}, {3950, 70},
    {3910, 65}, {3870, 60}, {3850, 55}, {3840, 50}, {3820, 45}, {3800, 40}, {3790, 35},
    {3770, 30}, {3750, 25}, {3730, 20}, {3710, 15}, {3690, 10}, {3610, 5}, {3270, 0},
};

static double Percent(double mv) {
    const int n = sizeof(kCurve) / sizeof(kCurve[0]);
    if (mv >= kCurve[0][0]) return 100;
    if (mv <= kCurve[n - 1][0]) return 0;
    for (int i = 0; i + 1 < n; i++) {
        if (mv >= kCurve[i + 1][0]) {
            double t = (mv - kCurve[i + 1][0]) / (kCurve[i][0] - kCurve[i + 1][0]);
            return kCurve[i + 1][1] + t * (kCurve[i][1] - kCurve[i + 1][1]);
        }
    }
    return 0;
}

static NSString *Hex(const uint8_t *b, size_t n) {
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < n; i++) [s appendFormat:@"%02x ", b[i]];
    return s;
}

static BOOL StartJoyCon(uint16_t pid, NSMutableArray *keep) {
    // Find the device, then its child interface with bInterfaceNumber 1.
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    NSMutableDictionary *m = (__bridge NSMutableDictionary *)match;
    m[@"idVendor"] = @0x057E;
    m[@"idProduct"] = @(pid);
    io_service_t device = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (!device) { printf("0x%04x: device not found\n", pid); return NO; }
    io_service_t service = 0;
    io_iterator_t children = 0;
    IORegistryEntryGetChildIterator(device, kIOServicePlane, &children);
    io_service_t child;
    while ((child = IOIteratorNext(children))) {
        CFTypeRef num = IORegistryEntryCreateCFProperty(child, CFSTR("bInterfaceNumber"), kCFAllocatorDefault, 0);
        BOOL isOne = num && [(__bridge NSNumber *)num intValue] == 1 && IOObjectConformsTo(child, "IOUSBHostInterface");
        if (num) CFRelease(num);
        if (isOne && !service) service = child; else IOObjectRelease(child);
    }
    IOObjectRelease(children);
    IOObjectRelease(device);
    if (!service) { printf("0x%04x: bulk interface not found\n", pid); return NO; }

    NSError *error = nil;
    IOUSBHostInterface *iface = [[IOUSBHostInterface alloc] initWithIOService:service
        options:IOUSBHostObjectInitOptionsNone queue:nil error:&error interestHandler:nil];
    IOObjectRelease(service);
    if (!iface) { printf("0x%04x: open failed: %s\n", pid, error.description.UTF8String); return NO; }

    uint8_t outAddr = 0, inAddr = 0;
    const IOUSBConfigurationDescriptor *config = iface.configurationDescriptor;
    const IOUSBInterfaceDescriptor *ifd = iface.interfaceDescriptor;
    const IOUSBEndpointDescriptor *ep = NULL;
    while ((ep = IOUSBGetNextEndpointDescriptor(config, ifd, (const IOUSBDescriptorHeader *)ep))) {
        if (IOUSBGetEndpointType(ep) != kIOUSBEndpointTypeBulk) continue;
        if (IOUSBGetEndpointDirection(ep) == kIOUSBEndpointDirectionOut) outAddr = ep->bEndpointAddress;
        else inAddr = ep->bEndpointAddress;
    }
    IOUSBHostPipe *outPipe = [iface copyPipeWithAddress:outAddr error:&error];
    IOUSBHostPipe *inPipe = [iface copyPipeWithAddress:inAddr error:&error];
    if (!outPipe || !inPipe) { printf("0x%04x: pipes failed: %s\n", pid, error.description.UTF8String); return NO; }
    printf("0x%04x: bulk out 0x%02x in 0x%02x\n", pid, outAddr, inAddr);

    static const uint8_t seq[][28] = {
        {0x07, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00},
        {0x0c, 0x91, 0x00, 0x02, 0x00, 0x04, 0x00, 0x00, 0x27, 0x00, 0x00, 0x00},
        {0x11, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00},
        {0x0a, 0x91, 0x00, 0x08, 0x00, 0x14, 0x00, 0x00, 0x01, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
         0xff, 0x35, 0x00, 0x46, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00},
        {0x0c, 0x91, 0x00, 0x04, 0x00, 0x04, 0x00, 0x00, 0x27, 0x00, 0x00, 0x00},
        {0x01, 0x91, 0x00, 0x0c, 0x00, 0x00, 0x00, 0x00},
        {0x01, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00},
        {0x08, 0x91, 0x00, 0x02, 0x00, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00},
        {0x03, 0x91, 0x00, 0x0a, 0x00, 0x04, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00},
        {0x03, 0x91, 0x00, 0x0d, 0x00, 0x08, 0x00, 0x00, 0x01, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff},
    };
    for (size_t i = 0; i < sizeof(seq) / sizeof(seq[0]); i++) {
        NSUInteger len = seq[i][5] + 8, done = 0;
        NSMutableData *out = [NSMutableData dataWithBytes:seq[i] length:len];
        if (![outPipe sendIORequestWithData:out bytesTransferred:&done completionTimeout:1.0 error:&error]) {
            printf("0x%04x: send %zu failed: %s\n", pid, i, error.description.UTF8String);
            return NO;
        }
        NSMutableData *in = [NSMutableData dataWithLength:64];
        done = 0;
        BOOL ok = [inPipe sendIORequestWithData:in bytesTransferred:&done completionTimeout:0.1 error:nil];
        printf("0x%04x: cmd %02x/%02x reply %s\n", pid, seq[i][0], seq[i][3],
               ok ? Hex(in.bytes, MIN(done, (NSUInteger)16)).UTF8String : "(none)");
    }
    [keep addObjectsFromArray:@[iface, outPipe, inPipe]];
    return YES;
}

@interface Side : NSObject
@property NSString *name;
@property NSInteger count;
@property NSMutableData *buffer;
@property NSData *last;
@end
@implementation Side
@end

static void OnReport(void *context, IOReturn result, void *sender, IOHIDReportType type,
                     uint32_t reportID, uint8_t *report, CFIndex length) {
    Side *side = (__bridge Side *)context;
    side.count += 1;
    side.last = [NSData dataWithBytes:report length:length];
    if (side.count == 1) {
        printf("%s first report id=0x%02x len=%ld\n", side.name.UTF8String, reportID, (long)length);
        for (CFIndex row = 0; row < length; row += 16)
            printf("  %02lx: %s\n", (long)row, Hex(report + row, MIN(16, length - row)).UTF8String);
    }
}

static NSMutableArray *gSides;

static void OnMatch(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    Side *side = [Side new];
    side.name = (__bridge NSString *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductKey));
    side.buffer = [NSMutableData dataWithLength:128];
    [gSides addObject:side];
    IOHIDDeviceRegisterInputReportCallback(device, side.buffer.mutableBytes, side.buffer.length,
                                           OnReport, (__bridge void *)side);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        double seconds = argc > 1 ? atof(argv[1]) : 6;
        gSides = [NSMutableArray array];
        IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
        NSArray *matches = @[@{@kIOHIDVendorIDKey: @0x057E, @kIOHIDProductIDKey: @0x2066},
                             @{@kIOHIDVendorIDKey: @0x057E, @kIOHIDProductIDKey: @0x2067}];
        IOHIDManagerSetDeviceMatchingMultiple(manager, (__bridge CFArrayRef)matches);
        IOHIDManagerRegisterDeviceMatchingCallback(manager, OnMatch, NULL);
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
        IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);

        NSMutableArray *keep = [NSMutableArray array];
        StartJoyCon(0x2067, keep);
        StartJoyCon(0x2066, keep);

        for (double t = 0; t < seconds; t += 1.0) {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, false);
            for (Side *s in gSides) {
                const uint8_t *b = s.last.bytes;
                if (s.last.length < 0x24) { printf("%s: %ld reports, none long enough\n", s.name.UTF8String, (long)s.count); continue; }
                int mv = b[0x20] | (b[0x21] << 8);
                printf("%s: %ld reports  %d mV ≈ %.0f%%  charge byte 0x%02x  0x23=0x%02x\n",
                       s.name.UTF8String, (long)s.count, mv, Percent(mv), b[0x22], b[0x23]);
            }
        }
    }
    return 0;
}
