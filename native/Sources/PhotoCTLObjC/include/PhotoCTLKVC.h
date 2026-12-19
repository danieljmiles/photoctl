#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// `valueForKey:` that returns nil instead of raising `NSUnknownKeyException`.
///
/// Swift cannot catch that Objective-C exception. Unguarded
/// `value(forKey:)` on a private PhotoKit key aborted PhotoCTL Capability Host
/// (SIGABRT) on macOS 26/27.
id _Nullable PhotoCTLSafeValueForKey(id object, NSString *key);

/// `valueForKeyPath:` that returns nil instead of raising.
id _Nullable PhotoCTLSafeValueForKeyPath(id object, NSString *keyPath);

/// Run `block` and return nil if it raises an Objective-C exception.
id _Nullable PhotoCTLPerformCatching(id _Nullable (^block)(void));

/// Resolve a batch in one PhotoKit call. Missing or failed mappings are omitted;
/// an Objective-C exception returns an empty dictionary.
NSDictionary<NSString *, NSString *> *PhotoCTLSafeCloudIdentifiers(id library, NSArray<NSString *> *localIdentifiers);

/// PhotoKit `localIdentifierMappingsForCloudIdentifiers:` that returns nil
/// instead of raising. `library` is a `PHPhotoLibrary`.
NSString * _Nullable PhotoCTLSafeLocalIdentifierForCloudToken(id library, NSString *cloudToken);

/// Probe whether cloud-identifier mapping is callable without raising.
BOOL PhotoCTLSafeCloudIdentifierMappingsAvailable(id library);

/// Raises inside `PhotoCTLPerformCatching` so tests can assert nil.
id _Nullable PhotoCTLRaiseThenCatchForTests(void);

NS_ASSUME_NONNULL_END
