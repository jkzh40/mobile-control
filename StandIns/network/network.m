// Copied from everlof/attrapp at 56adc6d, experiments/network/attrapp-network.m.
//
// MIT License
//
// Copyright (c) 2026 David Everlöf
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

// CFNetwork records a process's requests as HAR only in a development
// environment, which it takes from get-task-allow. A Simulator app lacks it.
// When CFNetwork asks, and only then, this library answers yes, as a device's
// Debug build would. Nothing else in the app gets a different answer.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <dlfcn.h>

typedef struct __SecTask *SecTaskRef;
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static BOOL FromCFNetwork(const void *caller) {
    Dl_info info;
    return dladdr(caller, &info) && info.dli_fname && strstr(info.dli_fname, "/CFNetwork.framework/");
}

static CFTypeRef Entitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error) {
    if (entitlement && FromCFNetwork(__builtin_return_address(0))
        && (CFEqual(entitlement, CFSTR("get-task-allow"))
            || CFEqual(entitlement, CFSTR("com.apple.security.get-task-allow")))) {
        return CFRetain(kCFBooleanTrue);
    }
    return SecTaskCopyValueForEntitlement(task, entitlement, error);
}

__attribute__((used, section("__DATA,__interpose"))) static const struct {
    const void *replacement;
    const void *original;
} Interposed[] = {{(const void *)Entitlement, (const void *)SecTaskCopyValueForEntitlement}};
