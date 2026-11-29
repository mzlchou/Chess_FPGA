#include "serial_port.hpp"

#include <fcntl.h>
#include <poll.h>
#include <termios.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstring>

namespace {
speed_t toSpeed(int baud) {
    switch (baud) {
        case 9600: return B9600;
        case 19200: return B19200;
        case 38400: return B38400;
        case 57600: return B57600;
        case 115200: return B115200;
        default: throw SerialError("unsupported baud " + std::to_string(baud));
    }
}
std::string errnoText(const std::string& what) { return what + ": " + std::strerror(errno); }
}  // namespace

PosixSerial::PosixSerial(const std::string& path, int baud, int timeout_ms) : timeout_ms_(timeout_ms) {
    fd_ = ::open(path.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd_ < 0) throw SerialError(errnoText("open " + path));
    termios tio{};
    if (tcgetattr(fd_, &tio) != 0) throw SerialError(errnoText("tcgetattr"));
    cfmakeraw(&tio);
    tio.c_cflag |= CLOCAL | CREAD;
    tio.c_cflag &= ~(CSTOPB | PARENB | CRTSCTS);
    tio.c_cflag = (tio.c_cflag & ~CSIZE) | CS8;
    cfsetispeed(&tio, toSpeed(baud));
    cfsetospeed(&tio, toSpeed(baud));
    if (tcsetattr(fd_, TCSANOW, &tio) != 0) throw SerialError(errnoText("tcsetattr"));
    tcflush(fd_, TCIOFLUSH);
}

PosixSerial::~PosixSerial() {
    if (fd_ >= 0) ::close(fd_);
}

void PosixSerial::writeLine(const std::string& line) {
    std::string data = line + "\n";
    size_t off = 0;
    while (off < data.size()) {
        ssize_t n = ::write(fd_, data.data() + off, data.size() - off);
        if (n < 0) {
            if (errno == EAGAIN || errno == EINTR) {
                pollfd p{fd_, POLLOUT, 0};
                ::poll(&p, 1, 100);
                continue;
            }
            throw SerialError(errnoText("write"));
        }
        off += static_cast<size_t>(n);
    }
}

std::optional<std::string> PosixSerial::readLine() {
    using clock = std::chrono::steady_clock;
    const auto deadline = clock::now() + std::chrono::milliseconds(timeout_ms_);
    while (true) {
        auto nl = buf_.find('\n');
        if (nl != std::string::npos) {
            std::string line = buf_.substr(0, nl);
            buf_.erase(0, nl + 1);
            if (!line.empty() && line.back() == '\r') line.pop_back();
            return line;
        }
        auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - clock::now()).count();
        if (left <= 0) return std::nullopt;
        pollfd p{fd_, POLLIN, 0};
        int r = ::poll(&p, 1, static_cast<int>(left));
        if (r < 0 && errno != EINTR) throw SerialError(errnoText("poll"));
        if (r <= 0) continue;
        char tmp[512];
        ssize_t n = ::read(fd_, tmp, sizeof tmp);
        if (n < 0 && errno != EAGAIN && errno != EINTR) throw SerialError(errnoText("read"));
        if (n == 0) throw SerialError("serial port closed (unplugged?)");
        if (n > 0) buf_.append(tmp, static_cast<size_t>(n));
    }
}
