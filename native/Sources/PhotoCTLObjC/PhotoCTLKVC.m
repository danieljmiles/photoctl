#import "PhotoCTLKVC.h"

#import <Photos/Photos.h>
#import <string.h>

static BOOL PhotoCTLReturnTypeIsObject(const char *type) {
    return type != NULL && type[0] == '@';
}

static BOOL PhotoCTLReturnTypeIsBool(const char *type) {
    if (type == NULL || type[0] == '\0') {
        return NO;
    }
    return type[0] == 'c' || type[0] == 'C' || type[0] == 'B';
}

static id PhotoCTLInvokeGetter(id object, SEL selector) {
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 2) {
        return nil;
    }
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = object;
    invocation.selector = selector;
    @try {
        [invocation invoke];
    } @catch (NSException *exception) {
        return nil;
    }

    const char *type = signature.methodReturnType;
    if (PhotoCTLReturnTypeIsBool(type)) {
        BOOL value = NO;
        [invocation getReturnValue:&value];
        return @(value);
    }
    // Read into the getter's actual scalar type; a negative 32-bit value
    // copied into a 64-bit buffer otherwise becomes a large positive number.
#define PHOTOCTL_BOX_SCALAR(T) \
    if (strcmp(type, @encode(T)) == 0) { \
        T value = 0; \
        [invocation getReturnValue:&value]; \
        return @(value); \
    }
    PHOTOCTL_BOX_SCALAR(int)
    PHOTOCTL_BOX_SCALAR(unsigned int)
    PHOTOCTL_BOX_SCALAR(long)
    PHOTOCTL_BOX_SCALAR(unsigned long)
    PHOTOCTL_BOX_SCALAR(long long)
    PHOTOCTL_BOX_SCALAR(unsigned long long)
#undef PHOTOCTL_BOX_SCALAR
    if (PhotoCTLReturnTypeIsObject(type)) {
        __unsafe_unretained id value = nil;
        [invocation getReturnValue:&value];
        return value;
    }
    return nil;
}

id PhotoCTLSafeValueForKey(id object, NSString *key) {
    if (object == nil || key.length == 0) {
        return nil;
    }

    SEL selector = NSSelectorFromString(key);
    if ([object respondsToSelector:selector]) {
        id invoked = PhotoCTLInvokeGetter(object, selector);
        if (invoked != nil) {
            return invoked;
        }
    }

    @try {
        return [object valueForKey:key];
    } @catch (NSException *exception) {
        return nil;
    }
}

id PhotoCTLSafeValueForKeyPath(id object, NSString *keyPath) {
    if (object == nil || keyPath.length == 0) {
        return nil;
    }
    @try {
        return [object valueForKeyPath:keyPath];
    } @catch (NSException *exception) {
        return nil;
    }
}

id PhotoCTLPerformCatching(id (^block)(void)) {
    if (block == nil) {
        return nil;
    }
    @try {
        return block();
    } @catch (NSException *exception) {
        return nil;
    }
}

static PHCloudIdentifier *PhotoCTLCloudIdentifierFromToken(NSString *token) {
    if (token.length == 0) {
        return nil;
    }
    PHCloudIdentifier *cloud = nil;
    if (@available(macOS 15.2, *)) {
        cloud = [[PHCloudIdentifier alloc] initWithArchivalStringValue:token];
    }
    if (cloud == nil && [PHCloudIdentifier instancesRespondToSelector:@selector(initWithStringValue:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        cloud = [[PHCloudIdentifier alloc] initWithStringValue:token];
#pragma clang diagnostic pop
    }
    return cloud;
}

static NSString *PhotoCTLStringFromCloudIdentifier(PHCloudIdentifier *cloud) {
    if (cloud == nil) {
        return nil;
    }
    if (@available(macOS 15.2, *)) {
        NSString *archival = cloud.archivalStringValue;
        if (archival.length > 0) {
            return archival;
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return cloud.stringValue;
#pragma clang diagnostic pop
}

NSDictionary<NSString *, NSString *> *PhotoCTLSafeCloudIdentifiers(id library, NSArray<NSString *> *localIdentifiers) {
    if (library == nil || localIdentifiers.count == 0 || ![library isKindOfClass:[PHPhotoLibrary class]]) {
        return @{};
    }
    PHPhotoLibrary *photos = (PHPhotoLibrary *)library;
    @try {
        NSDictionary<NSString *, PHCloudIdentifierMapping *> *mappings =
            [photos cloudIdentifierMappingsForLocalIdentifiers:localIdentifiers];
        NSMutableDictionary<NSString *, NSString *> *result = [NSMutableDictionary dictionary];
        for (NSString *localIdentifier in localIdentifiers) {
            PHCloudIdentifierMapping *mapping = mappings[localIdentifier];
            if (mapping == nil || mapping.error != nil || mapping.cloudIdentifier == nil) {
                continue;
            }
            NSString *token = PhotoCTLStringFromCloudIdentifier(mapping.cloudIdentifier);
            if (token != nil) {
                result[localIdentifier] = token;
            }
        }
        return result;
    } @catch (NSException *exception) {
        return @{};
    }
}

NSString *PhotoCTLSafeLocalIdentifierForCloudToken(id library, NSString *cloudToken) {
    if (library == nil || cloudToken.length == 0 || ![library isKindOfClass:[PHPhotoLibrary class]]) {
        return nil;
    }
    PHPhotoLibrary *photos = (PHPhotoLibrary *)library;
    @try {
        PHCloudIdentifier *cloud = PhotoCTLCloudIdentifierFromToken(cloudToken);
        if (cloud == nil) {
            return nil;
        }
        NSDictionary<PHCloudIdentifier *, PHLocalIdentifierMapping *> *mappings =
            [photos localIdentifierMappingsForCloudIdentifiers:@[cloud]];
        PHLocalIdentifierMapping *mapping = mappings[cloud];
        if (mapping == nil || mapping.error != nil) {
            return nil;
        }
        NSString *local = mapping.localIdentifier;
        return local.length > 0 ? local : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

BOOL PhotoCTLSafeCloudIdentifierMappingsAvailable(id library) {
    if (library == nil || ![library isKindOfClass:[PHPhotoLibrary class]]) {
        return NO;
    }
    PHPhotoLibrary *photos = (PHPhotoLibrary *)library;
    @try {
        (void)[photos cloudIdentifierMappingsForLocalIdentifiers:@[]];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

id PhotoCTLRaiseThenCatchForTests(void) {
    return PhotoCTLPerformCatching(^{
        [NSException raise:NSGenericException format:@"photoctl-test"];
        return @"nope";
    });
}
