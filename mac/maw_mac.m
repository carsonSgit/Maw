#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <PDFKit/PDFKit.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <objc/runtime.h>
#include <stdint.h>

static NSMutableArray<NSString *> *g_paths;
static NSMutableDictionary<NSNumber *, NSDictionary *> *g_jobs;
static NSMutableDictionary<NSNumber *, PDFDocument *> *g_pdfs;
static NSMutableDictionary<NSNumber *, NSArray *> *g_found;
static dispatch_queue_t g_decode, g_pdf;
static int32_t g_next = 1;

static NSString *text(const uint8_t *p, size_t n) {
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
}

static void push_url(NSURL *url) {
    if (url.isFileURL) @synchronized(g_paths) { [g_paths addObject:url.path]; }
}

static void open_urls(id self, SEL _cmd, NSApplication *app, NSArray<NSURL *> *urls) {
    for (NSURL *u in urls) push_url(u);
}

static NSDragOperation drag_entered(id self, SEL _cmd, id<NSDraggingInfo> info) {
    return [info.draggingPasteboard canReadObjectForClasses:@[NSURL.class]
                                                    options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]
        ? NSDragOperationCopy : NSDragOperationNone;
}

static BOOL perform_drag(id self, SEL _cmd, id<NSDraggingInfo> info) {
    NSArray<NSURL *> *urls = [info.draggingPasteboard readObjectsForClasses:@[NSURL.class]
                                                                    options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count == 0) return NO;
    @synchronized(g_paths) { [g_paths addObject:[@"\x01" stringByAppendingString:urls.firstObject.path]]; }
    return YES;
}

void maw_start(void) {
    g_paths = [NSMutableArray new];
    g_jobs = [NSMutableDictionary new];
    g_pdfs = [NSMutableDictionary new];
    g_found = [NSMutableDictionary new];
    g_decode = dispatch_queue_create("maw.decode", DISPATCH_QUEUE_CONCURRENT);
    g_pdf = dispatch_queue_create("maw.pdf", DISPATCH_QUEUE_SERIAL);
    class_addMethod(NSClassFromString(@"UiAppDelegate"), @selector(application:openURLs:), (IMP)open_urls, "v@:@@");
    Class win = NSClassFromString(@"UiWinDelegate");
    class_addMethod(win, @selector(draggingEntered:), (IMP)drag_entered, "Q@:@");
    class_addMethod(win, @selector(draggingUpdated:), (IMP)drag_entered, "Q@:@");
    class_addMethod(win, @selector(performDragOperation:), (IMP)perform_drag, "c@:@");
}

void maw_accept_drops(void) {
    for (NSWindow *w in NSApp.windows) [w registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
}

int64_t maw_take_path(uint8_t *out, size_t cap) {
    @synchronized(g_paths) {
        if (g_paths.count == 0) return 0;
        NSData *d = [g_paths.firstObject dataUsingEncoding:NSUTF8StringEncoding];
        [g_paths removeObjectAtIndex:0];
        if (d.length > cap) return 0;
        memcpy(out, d.bytes, d.length);
        return (int64_t)d.length;
    }
}

int32_t maw_choose(void) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    if ([panel runModal] != NSModalResponseOK) return 0;
    push_url(panel.URL);
    return 1;
}

int32_t maw_save_panel(const uint8_t *name, size_t n) {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.canCreateDirectories = YES;
    panel.nameFieldStringValue = text(name, n);
    panel.allowedFileTypes = @[@"png", @"jpg", @"jpeg", @"tif", @"tiff"];
    if ([panel runModal] != NSModalResponseOK || !panel.URL.isFileURL) return 0;
    @synchronized(g_paths) { [g_paths addObject:[@"\x02" stringByAppendingString:panel.URL.path]]; }
    return 1;
}

static NSString *uti_for(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"]) return @"public.jpeg";
    if ([ext isEqualToString:@"tif"] || [ext isEqualToString:@"tiff"]) return @"public.tiff";
    if ([ext isEqualToString:@"gif"]) return @"com.compuserve.gif";
    if ([ext isEqualToString:@"bmp"]) return @"com.microsoft.bmp";
    if ([ext isEqualToString:@"heic"] || [ext isEqualToString:@"heif"]) return @"public.heic";
    return @"public.png";
}

int32_t maw_write_image(const uint8_t *path, size_t n, const uint8_t *px, size_t pn, uint32_t w, uint32_t h) {
    if (!path || !px || w < 1 || h < 1 || pn < (size_t)w * h * 4) return 0;
    NSString *dest = text(path, n);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, px, (size_t)w * h * 4, NULL);
    CGImageRef img = CGImageCreate(w, h, 8, 32, w * 4, space, (CGBitmapInfo)kCGImageAlphaLast, provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
    if (!img) return 0;
    NSURL *url = [NSURL fileURLWithPath:dest];
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)uti_for(dest), 1, NULL);
    if (!out) { CGImageRelease(img); return 0; }
    NSDictionary *opts = [uti_for(dest) isEqualToString:@"public.jpeg"] ? @{(__bridge id)kCGImageDestinationLossyCompressionQuality: @0.92} : nil;
    CGImageDestinationAddImage(out, img, (__bridge CFDictionaryRef)opts);
    BOOL ok = CGImageDestinationFinalize(out);
    CFRelease(out);
    CGImageRelease(img);
    return ok ? 1 : 0;
}

int32_t maw_is_dark(void) {
    return [[NSUserDefaults.standardUserDefaults stringForKey:@"AppleInterfaceStyle"] isEqualToString:@"Dark"];
}

static int32_t new_job(void) {
    @synchronized(g_jobs) { return g_next++; }
}

static void finish(int32_t job, NSData *rgba, size_t w, size_t h) {
    @synchronized(g_jobs) {
        g_jobs[@(job)] = rgba ? @{@"px": rgba, @"w": @(w), @"h": @(h)} : @{};
    }
}

static void finish_bitmap(int32_t job, size_t w, size_t h, void (^draw)(CGContextRef)) {
    NSMutableData *px = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = px ? CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4, space,
                                               (CGBitmapInfo)kCGImageAlphaPremultipliedLast) : NULL;
    CGColorSpaceRelease(space);
    if (!c) { finish(job, nil, 0, 0); return; }
    draw(c);
    CGContextRelease(c);
    uint8_t *p = px.mutableBytes;
    for (size_t i = 0; i < w * h * 4; i += 4) {
        uint32_t a = p[i + 3];
        if (a == 0 || a == 255) continue;
        for (int k = 0; k < 3; k++) {
            uint32_t v = (p[i + k] * 255u + a / 2) / a;
            p[i + k] = (uint8_t)(v > 255 ? 255 : v);
        }
    }
    finish(job, px, w, h);
}

static void finish_image(int32_t job, CGImageRef img) {
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    finish_bitmap(job, w, h, ^(CGContextRef c) { CGContextDrawImage(c, CGRectMake(0, 0, w, h), img); });
}

int32_t maw_image(const uint8_t *path, size_t n, uint32_t max_px) {
    NSURL *url = [NSURL fileURLWithPath:text(path, n)];
    int32_t job = new_job();
    dispatch_async(g_decode, ^{ @autoreleasepool {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize: @(max_px),
        }) : NULL;
        if (src) CFRelease(src);
        if (img) { finish_image(job, img); CGImageRelease(img); } else finish(job, nil, 0, 0);
    } });
    return job;
}

/// Full-size decode with orientation applied. Save uses this, not the 2600 px thumbnail.
int32_t maw_image_full(const uint8_t *path, size_t n) {
    NSURL *url = [NSURL fileURLWithPath:text(path, n)];
    int32_t job = new_job();
    dispatch_async(g_decode, ^{ @autoreleasepool {
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        CGImageRef img = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        }) : NULL;
        if (src) CFRelease(src);
        if (img) { finish_image(job, img); CGImageRelease(img); } else finish(job, nil, 0, 0);
    } });
    return job;
}

/// Upright pixel size from the file's header alone.
int32_t maw_image_size(const uint8_t *path, size_t n, float *out, size_t cap) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:text(path, n)], NULL);
    if (!src) return 0;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    float w = [p[(id)kCGImagePropertyPixelWidth] floatValue], h = [p[(id)kCGImagePropertyPixelHeight] floatValue];
    if (w < 1 || h < 1 || cap < 2) return 0;
    bool turned = [p[(id)kCGImagePropertyOrientation] intValue] > 4;
    out[0] = turned ? h : w;
    out[1] = turned ? w : h;
    return 1;
}

int32_t maw_preview(const uint8_t *path, size_t n, uint32_t max_px) {
    int32_t job = new_job();
    QLThumbnailGenerationRequest *r = [[QLThumbnailGenerationRequest alloc]
        initWithFileAtURL:[NSURL fileURLWithPath:text(path, n)] size:CGSizeMake(max_px / 2.0, max_px / 2.0) scale:2
        representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:r
        completionHandler:^(QLThumbnailRepresentation *t, NSError *e) {
            if (t) finish_image(job, t.CGImage); else finish(job, nil, 0, 0);
        }];
    return job;
}

/// Opens a PDF and writes each page's width and height in points. Returns the page count, or -1.
int32_t maw_pdf_open(const uint8_t *path, size_t n, int32_t doc, float *sizes, size_t cap) {
    PDFDocument *d = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:text(path, n)]];
    if (!d || d.isLocked) return -1;
    NSUInteger pages = d.pageCount;
    for (NSUInteger i = 0; i < pages && i * 2 + 1 < cap; i++) {
        PDFPage *p = [d pageAtIndex:i];
        CGRect box = [p boundsForBox:kPDFDisplayBoxCropBox];
        bool turned = p.rotation % 180 != 0;
        sizes[i * 2] = turned ? box.size.height : box.size.width;
        sizes[i * 2 + 1] = turned ? box.size.width : box.size.height;
    }
    @synchronized(g_pdfs) { g_pdfs[@(doc)] = d; }
    return (int32_t)pages;
}

static PDFDocument *pdf(int32_t doc) { @synchronized(g_pdfs) { return g_pdfs[@(doc)]; } }

void maw_pdf_close(int32_t doc) {
    @synchronized(g_pdfs) { [g_pdfs removeObjectForKey:@(doc)]; }
    @synchronized(g_found) { [g_found removeObjectForKey:@(doc)]; }
}

int32_t maw_pdf_page(int32_t doc, uint32_t page, uint32_t w, uint32_t h) {
    PDFDocument *d = pdf(doc);
    int32_t job = new_job();
    dispatch_async(g_pdf, ^{ @autoreleasepool {
        PDFPage *p = [d pageAtIndex:page];
        if (!p) { finish(job, nil, 0, 0); return; }
        CGRect box = [p boundsForBox:kPDFDisplayBoxCropBox];
        CGFloat pw = p.rotation % 180 ? box.size.height : box.size.width;
        finish_bitmap(job, w, h, ^(CGContextRef c) {
            CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            CGContextFillRect(c, CGRectMake(0, 0, w, h));
            CGContextScaleCTM(c, w / pw, w / pw);
            [p drawWithBox:kPDFDisplayBoxCropBox toContext:c];
        });
    } });
    return job;
}

void maw_pdf_find(int32_t doc, const uint8_t *needle, size_t n) {
    PDFDocument *d = pdf(doc);
    NSString *s = text(needle, n);
    @synchronized(g_found) { [g_found removeObjectForKey:@(doc)]; }
    dispatch_async(g_pdf, ^{ @autoreleasepool {
        NSMutableArray *hits = [NSMutableArray new];
        for (PDFSelection *sel in [d findString:s withOptions:NSCaseInsensitiveSearch]) {
            for (PDFSelection *line in sel.selectionsByLine) {
                PDFPage *p = line.pages.firstObject;
                if (!p) continue;
                CGRect box = [p boundsForBox:kPDFDisplayBoxCropBox], r = [line boundsForPage:p];
                [hits addObject:@[@([d indexForPage:p]), @((r.origin.x - box.origin.x) / box.size.width),
                                  @(1 - (CGRectGetMaxY(r) - box.origin.y) / box.size.height),
                                  @(r.size.width / box.size.width), @(r.size.height / box.size.height)]];
            }
            if (hits.count >= 10000) break;
        }
        @synchronized(g_found) { g_found[@(doc)] = @[s, hits]; }
    } });
}

static NSData *gray(PDFDocument *d, NSUInteger i, size_t w, size_t h) {
    NSMutableData *px = [NSMutableData dataWithLength:w * h];
    PDFPage *p = i < d.pageCount ? [d pageAtIndex:i] : nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceGray();
    CGContextRef c = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w, space, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(space);
    if (!c) return px;
    CGContextSetGrayFillColor(c, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w, h));
    if (p) {
        CGRect box = [p boundsForBox:kPDFDisplayBoxCropBox];
        CGFloat pw = p.rotation % 180 ? box.size.height : box.size.width;
        CGContextScaleCTM(c, w / pw, w / pw);
        [p drawWithBox:kPDFDisplayBoxCropBox toContext:c];
    }
    CGContextRelease(c);
    return px;
}

/// Finds where pages look different. The boxes come back through `maw_pdf_found` under `key`.
void maw_pdf_compare(int32_t doc, int32_t newer, const uint8_t *key, size_t n) {
    PDFDocument *a = pdf(doc), *b = pdf(newer);
    NSString *s = text(key, n);
    dispatch_async(g_pdf, ^{
        NSMutableArray *hits = [NSMutableArray new];
        for (NSUInteger i = 0; i < MAX(a.pageCount, b.pageCount) && hits.count < 10000; i++) @autoreleasepool {
            PDFPage *p = i < a.pageCount ? [a pageAtIndex:i] : [b pageAtIndex:i];
            CGRect box = [p boundsForBox:kPDFDisplayBoxCropBox];
            bool turned = p.rotation % 180 != 0;
            size_t w = (size_t)MIN(MAX(turned ? box.size.height : box.size.width, 1), 2000);
            size_t h = (size_t)MIN(MAX(turned ? box.size.width : box.size.height, 1), 2000);
            NSData *da = gray(a, i, w, h), *db = gray(b, i, w, h);
            const uint8_t *x = da.bytes, *y = db.bytes;
            size_t top = 0, seen = 0, left = w, right = 0;
            for (size_t r = 0; r <= h; r++) {
                bool differs = false;
                for (size_t k = 0; r < h && k < w; k++) {
                    if (abs(x[r * w + k] - y[r * w + k]) <= 40) continue;
                    if (!differs && right == 0) top = r;
                    differs = true;
                    left = MIN(left, k);
                    right = MAX(right, k + 1);
                }
                if (differs) seen = r;
                if (right > 0 && (r == h || r > seen + 5)) {
                    [hits addObject:@[@(i), @(((double)left - 3) / w), @(((double)top - 3) / h),
                                      @(((double)right - left + 6) / w), @(((double)seen - top + 7) / h)]];
                    left = w;
                    right = 0;
                }
            }
        }
        @synchronized(g_found) { g_found[@(doc)] = @[s, hits]; }
    });
}

/// Five numbers per match: page, then left, top, width and height as shares of the page.
/// Returns -1 until the search for `needle` is done.
int64_t maw_pdf_found(int32_t doc, const uint8_t *needle, size_t n, float *out, size_t cap) {
    NSArray *f;
    @synchronized(g_found) { f = g_found[@(doc)]; }
    if (!f || ![f[0] isEqualToString:text(needle, n)]) return -1;
    size_t k = 0;
    for (NSArray<NSNumber *> *hit in f[1]) {
        if (k + 5 > cap) break;
        for (NSNumber *v in hit) out[k++] = v.floatValue;
    }
    return (int64_t)(k / 5);
}

/// 0 while the job runs, 1 with the size once it is ready, -1 if it failed.
int32_t maw_job(int32_t job, uint32_t *size, size_t cap) {
    @synchronized(g_jobs) {
        NSDictionary *j = g_jobs[@(job)];
        if (!j) return 0;
        if (!j[@"px"] || cap < 2) { [g_jobs removeObjectForKey:@(job)]; return -1; }
        size[0] = [j[@"w"] unsignedIntValue];
        size[1] = [j[@"h"] unsignedIntValue];
        return 1;
    }
}

int32_t maw_job_take(int32_t job, uint8_t *out, size_t cap) {
    NSData *px;
    @synchronized(g_jobs) {
        px = g_jobs[@(job)][@"px"];
        [g_jobs removeObjectForKey:@(job)];
    }
    if (!px || px.length > cap) return 0;
    memcpy(out, px.bytes, px.length);
    return 1;
}
