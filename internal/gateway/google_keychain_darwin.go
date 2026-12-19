//go:build darwin && cgo

package gateway

/*
#cgo LDFLAGS: -framework CoreFoundation -framework Security
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdlib.h>

// Use the login keychain and the same service/account attributes as the
// released application. Data-protection access groups would change the store.
static CFMutableDictionaryRef fauteuil_secret_query(const char *service) {
    CFStringRef label = CFStringCreateWithCString(NULL, service, kCFStringEncodingUTF8);
    if (!label) return NULL;
    CFMutableDictionaryRef q = CFDictionaryCreateMutable(NULL, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (q) {
        CFDictionarySetValue(q, kSecClass, kSecClassGenericPassword);
        CFDictionarySetValue(q, kSecAttrService, label);
        CFDictionarySetValue(q, kSecAttrAccount, CFSTR("cinema"));
    }
    CFRelease(label);
    return q;
}

static OSStatus fauteuil_secret_get(const char *service, CFDataRef *secret) {
    CFMutableDictionaryRef q = fauteuil_secret_query(service);
    if (!q) return errSecAllocate;
    CFDictionarySetValue(q, kSecReturnData, kCFBooleanTrue);
    CFDictionarySetValue(q, kSecMatchLimit, kSecMatchLimitOne);
    CFTypeRef value = NULL;
    OSStatus status = SecItemCopyMatching(q, &value);
    CFRelease(q);
    if (status != errSecSuccess) return status;
    if (!value || CFGetTypeID(value) != CFDataGetTypeID()) {
        if (value) CFRelease(value);
        return errSecDecode;
    }
    *secret = (CFDataRef)value;
    return errSecSuccess;
}

static OSStatus fauteuil_secret_put(const char *service, const UInt8 *bytes, CFIndex length) {
    CFMutableDictionaryRef q = fauteuil_secret_query(service);
    if (!q) return errSecAllocate;
    CFDataRef value = CFDataCreate(NULL, bytes, length);
    if (!value) {
        CFRelease(q);
        return errSecAllocate;
    }
    const void *keys[] = { kSecValueData };
    const void *values[] = { value };
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!attrs) {
        CFRelease(value);
        CFRelease(q);
        return errSecAllocate;
    }
    OSStatus status = SecItemUpdate(q, attrs);
    if (status == errSecItemNotFound) {
        CFDictionarySetValue(q, kSecValueData, value);
        status = SecItemAdd(q, NULL);
        if (status == errSecDuplicateItem) {
            CFDictionaryRemoveValue(q, kSecValueData);
            status = SecItemUpdate(q, attrs);
        }
    }
    CFRelease(attrs);
    CFRelease(value);
    CFRelease(q);
    return status;
}

static OSStatus fauteuil_secret_remove(const char *service) {
    CFMutableDictionaryRef q = fauteuil_secret_query(service);
    if (!q) return errSecAllocate;
    OSStatus status = SecItemDelete(q);
    CFRelease(q);
    return status;
}
*/
import "C"

import "unsafe"

type systemGoogleSecrets struct{}

func (systemGoogleSecrets) get(name string) (string, error) {
	service := C.CString(keychainService + name)
	defer C.free(unsafe.Pointer(service))
	var value C.CFDataRef
	switch C.fauteuil_secret_get(service, &value) {
	case C.errSecItemNotFound:
		return "", nil
	case C.errSecSuccess:
	default:
		return "", errKeychain
	}
	defer C.CFRelease(C.CFTypeRef(value))
	size := C.CFDataGetLength(value)
	if size <= 0 || size > 1<<20 {
		return "", errKeychain
	}
	return string(C.GoBytes(unsafe.Pointer(C.CFDataGetBytePtr(value)), C.int(size))), nil
}

func (systemGoogleSecrets) put(name, value string) error {
	if len(value) == 0 || len(value) > 1<<20 {
		return errKeychain
	}
	service := C.CString(keychainService + name)
	defer C.free(unsafe.Pointer(service))
	bytes := C.CBytes([]byte(value))
	defer C.free(bytes)
	if C.fauteuil_secret_put(service, (*C.UInt8)(bytes), C.CFIndex(len(value))) != C.errSecSuccess {
		return errKeychain
	}
	return nil
}

func (systemGoogleSecrets) remove(name string) error {
	service := C.CString(keychainService + name)
	defer C.free(unsafe.Pointer(service))
	switch C.fauteuil_secret_remove(service) {
	case C.errSecItemNotFound, C.errSecSuccess:
		return nil
	default:
		return errKeychain
	}
}
