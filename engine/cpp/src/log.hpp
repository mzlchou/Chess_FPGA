// Tiny logger: 0 = warnings, 1 = info, 2 = debug (serial traffic). Set from -v on the command line.
#pragma once

#include <iostream>
#include <string>

namespace logx {
inline int& level() {
    static int l = 0;
    return l;
}
inline void warn(const std::string& s) { std::cerr << "WARN  " << s << "\n"; }
inline void info(const std::string& s) { if (level() >= 1) std::cerr << "INFO  " << s << "\n"; }
inline void debug(const std::string& s) { if (level() >= 2) std::cerr << "DEBUG " << s << "\n"; }
}  // namespace logx
