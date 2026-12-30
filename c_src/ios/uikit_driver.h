#ifndef VITRO_IOS_UIKIT_DRIVER_H
#define VITRO_IOS_UIKIT_DRIVER_H

#import <UIKit/UIKit.h>
#include "../vitro_driver.h"
#include "../vitro_protocol.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct vitro_safe_area_insets {
    CGFloat top;
    CGFloat right;
    CGFloat bottom;
    CGFloat left;
} vitro_safe_area_insets_t;

typedef void (*vitro_ios_safe_area_cb)(vitro_safe_area_insets_t insets, void * _Nullable userdata);

@interface VitroUIKitDriver : NSObject

@property (nonatomic, assign, readonly) UIEdgeInsets safeAreaInsets;
@property (nonatomic, assign) CGFloat keyboardHeight;

- (instancetype)initWithEventCallback:(nullable vitro_event_cb)callback
                             userdata:(nullable void *)userdata;

- (void)setSafeAreaCallback:(nullable vitro_ios_safe_area_cb)callback
                   userdata:(nullable void *)userdata;

- (int)applyBatchBytes:(const uint8_t *)buf length:(size_t)len;

@end

int vitro_uikit_apply_batch(VitroUIKitDriver *driver, const uint8_t *buf, size_t len);

int vitro_ios_measure_text_batch(
    const vitro_text_query_t *queries,
    size_t count,
    vitro_text_result_t *out_results
);

NS_ASSUME_NONNULL_END

#endif /* VITRO_IOS_UIKIT_DRIVER_H */
