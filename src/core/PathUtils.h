#pragma once

#include <string>

namespace ff {

// Quote a path for safe insertion into a POSIX shell command line.
inline std::string shellQuote(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 2);
    out += '\'';
    for (char c : s) {
        if (c == '\'') out += "'\\''";
        else out += c;
    }
    out += '\'';
    return out;
}

}  // namespace ff
