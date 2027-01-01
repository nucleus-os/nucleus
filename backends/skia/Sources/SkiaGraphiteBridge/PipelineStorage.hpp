// The file a device's pipeline cache is kept in.

#pragma once

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <string>
#include <utility>
#if defined(_WIN32)
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include "include/core/SkData.h"
#include "include/gpu/graphite/PersistentPipelineStorage.h"

namespace bitmeadow::skia {

/// One open file of the pipeline cache, closed when it goes. Paths are
/// UTF-8.
class File {
public:
    File(const File &) = delete;
    File &operator=(const File &) = delete;
    File(File &&other) noexcept : handle_(other.handle_) { other.handle_ = invalid(); }
    ~File() { close(); }

#if defined(_WIN32)
    using Handle = HANDLE;
    static Handle invalid() { return INVALID_HANDLE_VALUE; }

    static std::wstring wide(const std::string &path) {
        int count = MultiByteToWideChar(CP_UTF8, 0, path.c_str(), -1, nullptr, 0);
        if (count <= 0) return {};
        std::wstring result(static_cast<size_t>(count), L'\0');
        MultiByteToWideChar(CP_UTF8, 0, path.c_str(), -1, result.data(), count);
        result.resize(static_cast<size_t>(count - 1));
        return result;
    }

    static File read(const std::string &path) {
        return File(CreateFileW(wide(path).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                                OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr));
    }
    static File create(const std::string &path) {
        return File(CreateFileW(wide(path).c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                FILE_ATTRIBUTE_NORMAL, nullptr));
    }
    uint64_t size() const {
        LARGE_INTEGER size{};
        if (!isOpen() || !GetFileSizeEx(handle_, &size) || size.QuadPart < 0) return 0;
        return static_cast<uint64_t>(size.QuadPart);
    }
    bool readAll(char *bytes, size_t count) {
        while (count > 0) {
            DWORD chunk = static_cast<DWORD>(std::min<size_t>(count, 1u << 30));
            DWORD n = 0;
            if (!ReadFile(handle_, bytes, chunk, &n, nullptr) || n == 0) return false;
            bytes += n;
            count -= n;
        }
        return true;
    }
    bool writeAll(const uint8_t *bytes, size_t count) {
        while (count > 0) {
            DWORD chunk = static_cast<DWORD>(std::min<size_t>(count, 1u << 30));
            DWORD n = 0;
            if (!WriteFile(handle_, bytes, chunk, &n, nullptr) || n == 0) return false;
            bytes += n;
            count -= n;
        }
        return true;
    }
    bool flush() { return FlushFileBuffers(handle_) != 0; }
    static bool replace(const std::string &from, const std::string &to) {
        return MoveFileExW(wide(from).c_str(), wide(to).c_str(),
                           MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
    }
    static void remove(const std::string &path) { DeleteFileW(wide(path).c_str()); }
    static unsigned long processID() { return GetCurrentProcessId(); }
    bool isOpen() const { return handle_ != INVALID_HANDLE_VALUE; }

private:
    void close() {
        if (isOpen()) CloseHandle(handle_);
        handle_ = invalid();
    }
#else
    using Handle = int;
    static Handle invalid() { return -1; }

    static File read(const std::string &path) {
        return File(::open(path.c_str(), O_RDONLY | O_CLOEXEC));
    }
    static File create(const std::string &path) {
        return File(::open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600));
    }
    uint64_t size() const {
        struct stat info {};
        if (!isOpen() || ::fstat(handle_, &info) != 0 || info.st_size < 0) return 0;
        return static_cast<uint64_t>(info.st_size);
    }
    bool readAll(char *bytes, size_t count) {
        while (count > 0) {
            ssize_t n = ::read(handle_, bytes, count);
            if (n <= 0) return false;
            bytes += n;
            count -= static_cast<size_t>(n);
        }
        return true;
    }
    bool writeAll(const uint8_t *bytes, size_t count) {
        while (count > 0) {
            ssize_t n = ::write(handle_, bytes, count);
            if (n <= 0) return false;
            bytes += n;
            count -= static_cast<size_t>(n);
        }
        return true;
    }
    bool flush() { return ::fsync(handle_) == 0; }
    static bool replace(const std::string &from, const std::string &to) {
        return ::rename(from.c_str(), to.c_str()) == 0;
    }
    static void remove(const std::string &path) { ::unlink(path.c_str()); }
    static long processID() { return static_cast<long>(::getpid()); }
    bool isOpen() const { return handle_ >= 0; }

private:
    void close() {
        if (isOpen()) ::close(handle_);
        handle_ = invalid();
    }
#endif

    explicit File(Handle handle) : handle_(handle) {}
    Handle handle_;
};

/// A pipeline cache kept in one file. A store writes a sibling file and
/// renames it over the cache, so a reader, another process included, sees
/// the old cache or the new one whole. The driver validates what loads, so a
/// cache from another driver version is discarded rather than trusted.
class FilePipelineStorage final : public skgpu::graphite::PersistentPipelineStorage {
public:
    FilePipelineStorage(std::string path, std::string source)
        : path_(std::move(path)), source_(std::move(source)) {}

    sk_sp<SkData> load() override {
        if (source_.empty()) return nullptr;
        // A cache past this is not one Graphite wrote.
        constexpr uint64_t limit = 256 << 20;
        sk_sp<SkData> data;
        File file = File::read(source_);
        uint64_t size = file.size();
        if (size > 0 && size <= limit) {
            sk_sp<SkData> read = SkData::MakeUninitialized(static_cast<size_t>(size));
            if (file.readAll(static_cast<char *>(read->writable_data()), read->size())) {
                data = std::move(read);
            }
        }
        loaded = data ? data->size() : 0;
        return data;
    }

    void store(const SkData &data) override {
        // Contexts on identical GPUs share the file, also within a process,
        // so each store writes a sibling of its own.
        static std::atomic<uint64_t> stores{0};
        std::string temporary = path_ + "." + std::to_string(File::processID()) + "-" +
                                std::to_string(stores.fetch_add(1)) + ".tmp";
        bool written = false;
        {
            File file = File::create(temporary);
            if (!file.isOpen()) return;
            written = file.writeAll(data.bytes(), data.size()) && file.flush();
        }
        if (!written || !File::replace(temporary, path_)) {
            File::remove(temporary);
        }
    }

    size_t loaded = 0;

private:
    std::string path_;
    std::string source_;
};

}  // namespace bitmeadow::skia
