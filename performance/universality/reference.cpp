#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

using byte = uint8_t;
using size = size_t;
using sum = uint64_t;

extern "C" sum kv(const byte *p, size len) {
    byte rows[4096] = {};
    sum result = 0;
    for (size i = 0; i + 4 <= len; i += 4) {
        auto &slot = rows[p[i] + ((p[i+1] & 15u) << 8)];
        result += (i + 1) * slot;
        switch (p[i+2] & 3) {
        case 0: slot = p[i+3]; break;
        case 1: slot = 0; break;
        }
    }
    return result;
}

extern "C" sum mq(const byte *p, size len) {
    sum result = 0;
    for (size i = 0; i + 2 <= len;) {
        const size n = p[i+1];
        if (i + 2 + n > len) break;
        if ((p[i] & 3) == 1) {
            result += (i + 1) * (n + 1);
            for (size j = 0; j < n; ++j) result += p[i+2+j];
        }
        i += n + 2;
    }
    return result;
}

// Skip directly to the next candidate. After one hit, skip the rest of the line.
extern "C" sum logs(const byte *p, size len) {
    sum count = 0;
    const auto *end = p + len;
    while (end - p >= 5) {
        p = static_cast<const byte *>(std::memchr(p, 'E', end - p - 4));
        if (!p) break;
        if (std::memcmp(p + 1, "RROR", 4) == 0) {
            ++count;
            p = static_cast<const byte *>(std::memchr(p, '\n', end - p));
            if (!p) break;
        }
        ++p;
    }
    return count;
}

extern "C" sum world(const byte *p, size len) {
    const size n = len / 2;
    std::vector<byte> x(p, p + n);
    for (unsigned tick = 0; tick < 32; ++tick) {
        for (size i = 0; i < n; ++i) x[i] += p[n+i];
    }
    sum result = 0;
    for (size i = 0; i < n; ++i) result += (i+1) * x[i];
    return result;
}

// The driver validates every little-endian CSR offset and target once.
extern "C" sum graph(const byte *p, size) {
    auto word = [p](size i) {
        uint32_t v;
        std::memcpy(&v, p + 4*i, 4);
        return v;
    };
    const size n = word(0);
    std::vector<byte> seen(n);
    std::vector<size> work;
    work.reserve(n);
    work.push_back(word(1));
    seen[work[0]] = 1;
    sum result = 0;
    for (size i = 0; i < work.size(); ++i) {
        const auto node = work[i];
        result += (i+1) * (node+1);
        for (size j = word(node+2), end = word(node+3); j < end; ++j) {
            const size target = word(n+3+j);
            if (!seen[target]) {
                seen[target] = 1;
                work.push_back(target);
            }
        }
    }
    return result;
}
