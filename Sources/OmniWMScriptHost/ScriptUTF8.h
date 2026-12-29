// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>

namespace omni_detail {
inline size_t utf8PrefixLength(const char *bytes, size_t length, size_t limit) {
    if (bytes == nullptr) { return 0; }
    if (length <= limit) { return length; }
    if (limit == 0 || (static_cast<unsigned char>(bytes[limit]) & 0xC0) != 0x80) { return limit; }
    size_t start = limit - 1;
    while (start > 0 && limit - start < 3 && (static_cast<unsigned char>(bytes[start]) & 0xC0) == 0x80) {
        start--;
    }
    unsigned char lead = static_cast<unsigned char>(bytes[start]);
    size_t width = lead >= 0xC2 && lead <= 0xDF ? 2
        : lead >= 0xE0 && lead <= 0xEF ? 3
        : lead >= 0xF0 && lead <= 0xF4 ? 4 : 0;
    return width > limit - start ? start : limit;
}

inline size_t utf8Width(const char *bytes, size_t remaining) {
    unsigned char first = static_cast<unsigned char>(bytes[0]);
    if (first < 0x80) { return 1; }
    size_t width = first >= 0xC2 && first <= 0xDF ? 2
        : first >= 0xE0 && first <= 0xEF ? 3
        : first >= 0xF0 && first <= 0xF4 ? 4 : 0;
    if (width == 0 || remaining < width) { return 0; }
    for (size_t index = 1; index < width; index++) {
        unsigned char next = static_cast<unsigned char>(bytes[index]);
        if (next < 0x80 || next > 0xBF) { return 0; }
    }
    unsigned char second = static_cast<unsigned char>(bytes[1]);
    if ((first == 0xE0 && second < 0xA0) || (first == 0xED && second >= 0xA0)
        || (first == 0xF0 && second < 0x90) || (first == 0xF4 && second >= 0x90)) { return 0; }
    return width;
}

inline bool validFlexCommandName(const char *bytes, size_t length) {
    bool nonSpace = false;
    for (size_t offset = 0; offset < length;) {
        size_t width = utf8Width(bytes + offset, length - offset);
        if (!width) { return false; }
        uint32_t value = static_cast<unsigned char>(bytes[offset]);
        if (width > 1) {
            value &= 0x7F >> width;
            for (size_t index = 1; index < width; index++) {
                value = (value << 6) | (static_cast<unsigned char>(bytes[offset + index]) & 0x3F);
            }
        }
        if (value < 0x20 || (value >= 0x7F && value <= 0x9F) || value == 0x2028 || value == 0x2029) {
            return false;
        }
        bool space = value == 0x20 || value == 0xA0 || value == 0x1680 || (value >= 0x2000 && value <= 0x200A)
            || value == 0x202F || value == 0x205F || value == 0x3000;
        nonSpace |= !space;
        offset += width;
    }
    return nonSpace;
}
}
