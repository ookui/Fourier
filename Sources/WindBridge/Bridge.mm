// Loaded only by --wind-worker. The application can launch without a Wind installation.
#import <Foundation/Foundation.h>
#include "WAPIWrapperCpp.h"

static NSString *text(const std::string &value) {
    return [NSString stringWithUTF8String:value.c_str()] ?: @"";
}

static NSArray *strings(const std::vector<std::string> &values) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:values.size()];
    for (const auto &value : values) [result addObject:text(value)];
    return result;
}

extern "C" char *FourierWindRequest(const char *input) {
    @autoreleasepool {
        if (!input) return strdup("{\"error\":\"缺少 Wind 请求\"}");
        NSDictionary *req = [NSJSONSerialization JSONObjectWithData:
            [NSData dataWithBytes:input length:strlen(input)] options:0 error:nullptr];
        if (![req isKindOfClass:NSDictionary.class] || ![req[@"op"] isKindOfClass:NSString.class])
            return strdup("{\"error\":\"Wind 请求格式错误\"}");
        NSString *op = req[@"op"];
        NSDictionary *reply = nil;
        try {
            if ([op isEqual:@"start"]) {
                if (![req[@"timeout"] isKindOfClass:NSNumber.class] || [req[@"timeout"] intValue] <= 0)
                    return strdup("{\"error\":\"Wind 登录超时参数无效\"}");
                int rc = CWAPIWrapperCpp::start("", "", [req[@"timeout"] intValue]);
                reply = @{@"errorCode": @(rc)};
            } else if ([op isEqual:@"isconnected"]) {
                reply = @{@"connected": @(CWAPIWrapperCpp::isconnected() != 0)};
            } else if ([op isEqual:@"stop"]) {
                reply = @{@"errorCode": @(CWAPIWrapperCpp::stop())};
            } else {
                WindData wd;
                if (![req[@"code"] isKindOfClass:NSString.class] || ![req[@"fields"] isKindOfClass:NSString.class] ||
                    (req[@"options"] && ![req[@"options"] isKindOfClass:NSString.class]) ||
                    ([op isEqual:@"wsd"] && (![req[@"start"] isKindOfClass:NSString.class] ||
                                              ![req[@"end"] isKindOfClass:NSString.class])))
                    return strdup("{\"error\":\"Wind 查询参数无效\"}");
                const char *code = [req[@"code"] UTF8String], *fields = [req[@"fields"] UTF8String];
                const char *options = [req[@"options"] UTF8String] ?: "";
                int rc;
                if ([op isEqual:@"wsd"])
                    rc = CWAPIWrapperCpp::wsd(wd, code, fields, [req[@"start"] UTF8String], [req[@"end"] UTF8String], options);
                else if ([op isEqual:@"wss"])
                    rc = CWAPIWrapperCpp::wss(wd, code, fields, options);
                else if ([op isEqual:@"wsq"])
                    rc = CWAPIWrapperCpp::wsq(wd, code, fields, options);
                else
                    return strdup("{\"error\":\"未知 Wind 接口\"}");
                NSMutableArray *data = [NSMutableArray arrayWithCapacity:wd.data.size()];
                for (const auto &row : wd.data) [data addObject:strings(row)];
                reply = @{@"errorCode": @(rc ? rc : wd.errorCode), @"fields": strings(wd.fields),
                          @"times": strings(wd.times), @"data": data};
            }
        } catch (const std::exception &e) {
            reply = @{@"error": text(e.what())};
        } catch (...) {
            reply = @{@"error": @"Wind SDK 异常"};
        }
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nullptr];
        return strndup(static_cast<const char *>(encoded.bytes), encoded.length);
    }
}
