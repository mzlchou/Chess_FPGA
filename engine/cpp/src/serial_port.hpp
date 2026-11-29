// Line-based serial port. PosixSerial uses termios, so it works on macOS and on the Kria (Linux).
#pragma once

#include <optional>
#include <stdexcept>
#include <string>

class Port {
   public:
    virtual ~Port() = default;
    virtual void writeLine(const std::string& line) = 0;  // adds the "\n"
    // One line without the "\n" or "\r", or nullopt if the timeout passes with no full line.
    virtual std::optional<std::string> readLine() = 0;
};

class SerialError : public std::runtime_error {
    using std::runtime_error::runtime_error;
};

class PosixSerial : public Port {
   public:
    // 8N1, raw mode, no flow control. timeout_ms applies to each readLine().
    PosixSerial(const std::string& path, int baud = 115200, int timeout_ms = 1000);
    ~PosixSerial() override;
    PosixSerial(const PosixSerial&) = delete;
    PosixSerial& operator=(const PosixSerial&) = delete;

    void writeLine(const std::string& line) override;
    std::optional<std::string> readLine() override;

   private:
    int fd_ = -1;
    int timeout_ms_;
    std::string buf_;  // bytes read past the last "\n"
};
