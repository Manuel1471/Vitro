#ifndef VITRO_MACOS_APPKIT_DRIVER_H
#define VITRO_MACOS_APPKIT_DRIVER_H

#import <Cocoa/Cocoa.h>
#include "../vitro_driver.h"

NS_ASSUME_NONNULL_BEGIN

@interface VitroAppKitDriver : NSObject

- (instancetype)initWithEventCallback:(vitro_event_cb)callback
                             userdata:(nullable void *)userdata;

- (int)applyBatchBytes:(const uint8_t *)buf length:(size_t)len;

@end

int vitro_appkit_apply_batch(VitroAppKitDriver *driver, const uint8_t *buf, size_t len);

NSImage *vitro_create_default_app_icon(void);
NSImage *vitro_create_app_icon_from_spec(NSString * _Nullable spec);
void vitro_apply_app_name(NSString * _Nullable name);
void vitro_apply_app_icon(NSString * _Nullable spec);

NS_ASSUME_NONNULL_END

#endif /* VITRO_MACOS_APPKIT_DRIVER_H */
