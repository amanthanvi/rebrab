//
//  KeyboardLight.m
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

#import "KeyboardLight.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <math.h>
#import <string.h>

// CoreBrightness is optional. Never send a private message unless the declared ABI matches.
@interface KeyboardBrightnessClient : NSObject
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (float)brightnessForKeyboard:(uint64_t)keyboard;
@end

static BOOL CompatibleClient(Class candidate) {
    if (!candidate || ![candidate isSubclassOfClass:NSObject.class]) return NO;
    Method ids = class_getInstanceMethod(candidate, @selector(copyKeyboardBacklightIDs));
    Method get = class_getInstanceMethod(candidate, @selector(brightnessForKeyboard:));
    if (!ids || !get || method_getNumberOfArguments(ids) != 2 || method_getNumberOfArguments(get) != 3) return NO;
    char idType[16] = {}, result[16] = {}, arg[16] = {};
    method_getReturnType(ids, idType, sizeof(idType));
    method_getReturnType(get, result, sizeof(result));
    method_getArgumentType(get, 2, arg, sizeof(arg));
    return !strcmp(idType, @encode(id)) && !strcmp(result, @encode(float)) && !strcmp(arg, @encode(uint64_t));
}

float RebrabKeyboardLightFromClient(NSObject *object) {
    @try {
        if (!CompatibleClient(object_getClass(object))) return -1;
        KeyboardBrightnessClient *client = (KeyboardBrightnessClient *)object;
        NSArray<NSNumber *> *ids = [client copyKeyboardBacklightIDs];
#if !__has_feature(objc_arc)
        [ids autorelease];
#endif
        if (![ids isKindOfClass:NSArray.class] || ids.count != 1) return -1;
        NSNumber *key = ids.firstObject;
        if (![key isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)key) == CFBooleanGetTypeID()) return -1;
        if (![key isEqualToNumber:@(key.unsignedLongLongValue)]) return -1;
        float level = [client brightnessForKeyboard:key.unsignedLongLongValue];
        return isfinite(level) && level >= 0 && level <= 1 ? level : -1;
    } @catch (NSException *exception) {
        return -1;
    }
}

static Class ClientClass(void) {
    static Class clientClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Always leave the once block normally, even when class initialization raises.
        @try {
            if (!dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LOCAL | RTLD_LAZY)) return;
            Class candidate = NSClassFromString(@"KeyboardBrightnessClient");
            if (CompatibleClient(candidate)) clientClass = candidate;
        } @catch (NSException *exception) {
            clientClass = Nil;
        }
    });
    return clientClass;
}

float RebrabKeyboardLight(void) {
    @autoreleasepool {
        @try {
            Class clientClass = ClientClass();
            if (!clientClass) return -1;
            NSObject *client = [[clientClass alloc] init];
#if !__has_feature(objc_arc)
            [client autorelease];
#endif
            return client ? RebrabKeyboardLightFromClient(client) : -1;
        } @catch (NSException *exception) {
            return -1;
        }
    }
}
