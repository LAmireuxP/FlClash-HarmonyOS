#include "napi/native_api.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <signal.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <unordered_map>
#include <vector>

extern "C" {
typedef void (*ConcordCallback)(void *context);
typedef bool (*ConcordDeliver)(void *context, const uint8_t *data, size_t len);
typedef bool (*ConcordProtect)(void *context, int32_t fd);

struct ConcordOhosHost {
    void *context;
    ConcordProtect protect;
    ConcordCallback release;
};

int32_t concord_start();
int32_t concord_set_platform_host(const ConcordOhosHost *host);
uint64_t concord_open_callback(ConcordDeliver deliver, void *context, ConcordCallback release);
int32_t concord_send(uint64_t session, const uint8_t *data, size_t len);
void concord_close(uint64_t session);
uint64_t concord_adopt_fd(int32_t fd);
}

struct SessionContext {
    napi_threadsafe_function deliver = nullptr;
    napi_threadsafe_function release = nullptr;
};

struct DeliverMessage {
    uint8_t *data = nullptr;
    size_t len = 0;
};

static void FreeDeliverMessage(DeliverMessage *message) {
    if (message == nullptr) {
        return;
    }
    free(message->data);
    delete message;
}

static void FinalizeDeliverBuffer(napi_env env, void *data, void *hint) {
    (void)env;
    (void)hint;
    free(data);
}

static void DeliverCallJs(napi_env env, napi_value js_callback, void *context, void *data) {
    (void)context;
    DeliverMessage *message = static_cast<DeliverMessage *>(data);
    if (env == nullptr || js_callback == nullptr) {
        FreeDeliverMessage(message);
        return;
    }
    if (message == nullptr) {
        napi_value receiver = nullptr;
        napi_get_undefined(env, &receiver);
        napi_call_function(env, receiver, js_callback, 0, nullptr, nullptr);
        return;
    }
    const size_t length = message->len;
    napi_value arraybuffer = nullptr;
    napi_status status = napi_ok;
    if (length > 0) {
        status = napi_create_external_arraybuffer(env, message->data, length, FinalizeDeliverBuffer, nullptr, &arraybuffer);
        if (status == napi_ok) {
            message->data = nullptr;
            message->len = 0;
        }
    } else {
        void *buffer = nullptr;
        status = napi_create_arraybuffer(env, 0, &buffer, &arraybuffer);
    }
    if (status == napi_ok) {
        napi_value array = nullptr;
        if (napi_create_typedarray(env, napi_uint8_array, length, arraybuffer, 0, &array) == napi_ok) {
            napi_value args[1] = {array};
            napi_value receiver = nullptr;
            napi_get_undefined(env, &receiver);
            napi_call_function(env, receiver, js_callback, 1, args, nullptr);
        }
    }
    FreeDeliverMessage(message);
}

static void ReleaseCallJs(napi_env env, napi_value js_callback, void *context, void *data) {
    (void)context;
    (void)data;
    if (env != nullptr && js_callback != nullptr) {
        napi_value receiver = nullptr;
        napi_get_undefined(env, &receiver);
        napi_call_function(env, receiver, js_callback, 0, nullptr, nullptr);
    }
}

static void DropSessionContext(SessionContext *context) {
    if (context == nullptr) {
        return;
    }
    if (context->deliver != nullptr) {
        napi_release_threadsafe_function(context->deliver, napi_tsfn_release);
    }
    if (context->release != nullptr) {
        napi_release_threadsafe_function(context->release, napi_tsfn_release);
    }
    delete context;
}

static bool ServerDeliver(void *context, const uint8_t *data, size_t len) {
    SessionContext *session = static_cast<SessionContext *>(context);
    DeliverMessage *message = new DeliverMessage();
    if (len > 0) {
        message->data = static_cast<uint8_t *>(malloc(len));
        if (message->data == nullptr) {
            delete message;
            return false;
        }
        memcpy(message->data, data, len);
        message->len = len;
    }
    if (napi_call_threadsafe_function(session->deliver, message, napi_tsfn_nonblocking) != napi_ok) {
        FreeDeliverMessage(message);
        return false;
    }
    return true;
}

static void ServerRelease(void *context) {
    SessionContext *session = static_cast<SessionContext *>(context);
    if (session->release != nullptr) {
        napi_call_threadsafe_function(session->release, nullptr, napi_tsfn_nonblocking);
    }
    DropSessionContext(session);
}

struct PendingProtect {
    int32_t id = 0;
    int32_t fd = -1;
    bool done = false;
    bool result = false;
    std::mutex mutex;
    std::condition_variable doorbell;
};

struct ProtectBridge {
    std::mutex mutex;
    napi_threadsafe_function function = nullptr;
    int32_t nextId = 0;
    std::unordered_map<int32_t, std::shared_ptr<PendingProtect>> calls;
};

static ProtectBridge g_bridge;

static void FailPendingProtects(std::vector<std::shared_ptr<PendingProtect>> &pending) {
    for (auto &call : pending) {
        std::lock_guard<std::mutex> lock(call->mutex);
        call->result = false;
        call->done = true;
        call->doorbell.notify_all();
    }
}

static void ProtectCallJs(napi_env env, napi_value js_callback, void *context, void *data) {
    (void)context;
    int32_t id = reinterpret_cast<intptr_t>(data);
    std::shared_ptr<PendingProtect> pending;
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        auto found = g_bridge.calls.find(id);
        if (found != g_bridge.calls.end()) {
            pending = found->second;
        }
    }
    if (pending == nullptr) {
        return;
    }
    if (env == nullptr || js_callback == nullptr) {
        std::lock_guard<std::mutex> lock(pending->mutex);
        pending->done = true;
        pending->doorbell.notify_all();
        return;
    }
    napi_value argv[2];
    napi_create_int32(env, pending->id, &argv[0]);
    napi_create_int32(env, pending->fd, &argv[1]);
    napi_value receiver = nullptr;
    napi_get_undefined(env, &receiver);
    if (napi_call_function(env, receiver, js_callback, 2, argv, nullptr) != napi_ok) {
        std::lock_guard<std::mutex> lock(pending->mutex);
        pending->done = true;
        pending->doorbell.notify_all();
    }
}

static bool ProtectCallback(void *context, int32_t fd) {
    (void)context;
    std::shared_ptr<PendingProtect> pending = std::make_shared<PendingProtect>();
    pending->fd = fd;
    napi_threadsafe_function function = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        if (g_bridge.function == nullptr) {
            return false;
        }
        if (napi_acquire_threadsafe_function(g_bridge.function) != napi_ok) {
            return false;
        }
        pending->id = ++g_bridge.nextId;
        g_bridge.calls[pending->id] = pending;
        function = g_bridge.function;
    }
    napi_status status = napi_call_threadsafe_function(
        function, reinterpret_cast<void *>(static_cast<intptr_t>(pending->id)), napi_tsfn_nonblocking);
    napi_release_threadsafe_function(function, napi_tsfn_release);
    if (status != napi_ok) {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        g_bridge.calls.erase(pending->id);
        return false;
    }
    bool ok = false;
    {
        std::unique_lock<std::mutex> lock(pending->mutex);
        const bool finished = pending->doorbell.wait_for(lock, std::chrono::milliseconds(3000),
                                                          [&pending] { return pending->done; });
        ok = finished && pending->result;
    }
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        g_bridge.calls.erase(pending->id);
    }
    return ok;
}

static napi_value Start(napi_env env, napi_callback_info info) {
    (void)info;
    napi_value result = nullptr;
    napi_create_int32(env, concord_start(), &result);
    return result;
}

static napi_value SetPlatformHost(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_valuetype type = napi_undefined;
    if (argc > 0) {
        napi_typeof(env, argv[0], &type);
    }
    ConcordOhosHost host = {};
    host.context = &g_bridge;
    host.protect = nullptr;
    host.release = nullptr;
    napi_threadsafe_function function = nullptr;
    if (argc > 0 && type != napi_undefined && type != napi_null) {
        napi_value name = nullptr;
        napi_create_string_utf8(env, "protect", NAPI_AUTO_LENGTH, &name);
        if (napi_create_threadsafe_function(env, argv[0], nullptr, name, 0, 1, nullptr, nullptr, nullptr,
                                            ProtectCallJs, &function) != napi_ok) {
            napi_value result = nullptr;
            napi_create_int32(env, -1, &result);
            return result;
        }
        host.protect = ProtectCallback;
    }
    napi_threadsafe_function previous = nullptr;
    std::vector<std::shared_ptr<PendingProtect>> pending;
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        previous = g_bridge.function;
        g_bridge.function = function;
        for (auto &entry : g_bridge.calls) {
            pending.push_back(entry.second);
        }
        g_bridge.calls.clear();
    }
    int32_t answer = concord_set_platform_host(&host);
    if (answer == 0) {
        FailPendingProtects(pending);
        if (previous != nullptr) {
            napi_release_threadsafe_function(previous, napi_tsfn_release);
        }
    } else {
        {
            std::lock_guard<std::mutex> lock(g_bridge.mutex);
            if (g_bridge.function == function) {
                g_bridge.function = previous;
            }
        }
        FailPendingProtects(pending);
        if (function != nullptr) {
            napi_release_threadsafe_function(function, napi_tsfn_release);
        }
    }
    napi_value result = nullptr;
    napi_create_int32(env, answer, &result);
    return result;
}

static napi_value ResolveProtect(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t id = 0;
    bool ok = false;
    if (argc > 0) {
        napi_get_value_int32(env, argv[0], &id);
    }
    if (argc > 1) {
        napi_get_value_bool(env, argv[1], &ok);
    }
    std::shared_ptr<PendingProtect> pending;
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        auto found = g_bridge.calls.find(id);
        if (found != g_bridge.calls.end()) {
            pending = found->second;
        }
    }
    if (pending != nullptr) {
        std::lock_guard<std::mutex> lock(pending->mutex);
        pending->result = ok;
        pending->done = true;
        pending->doorbell.notify_all();
    }
    return nullptr;
}

static napi_value OpenSession(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    SessionContext *context = new SessionContext();
    napi_value deliverName = nullptr;
    napi_create_string_utf8(env, "deliver", NAPI_AUTO_LENGTH, &deliverName);
    if (argc == 0 ||
        napi_create_threadsafe_function(env, argv[0], nullptr, deliverName, 0, 1, nullptr, nullptr, nullptr,
                                        DeliverCallJs, &context->deliver) != napi_ok) {
        delete context;
        napi_value result = nullptr;
        napi_create_int32(env, 0, &result);
        return result;
    }
    if (argc > 1) {
        napi_valuetype type = napi_undefined;
        napi_typeof(env, argv[1], &type);
        if (type == napi_function) {
            napi_value releaseName = nullptr;
            napi_create_string_utf8(env, "release", NAPI_AUTO_LENGTH, &releaseName);
            if (napi_create_threadsafe_function(env, argv[1], nullptr, releaseName, 0, 1, nullptr, nullptr, nullptr,
                                                ReleaseCallJs, &context->release) != napi_ok) {
                context->release = nullptr;
                DropSessionContext(context);
                napi_value result = nullptr;
                napi_create_int32(env, 0, &result);
                return result;
            }
        }
    }
    uint64_t session = concord_open_callback(ServerDeliver, context, ServerRelease);
    napi_value result = nullptr;
    napi_create_double(env, static_cast<double>(session), &result);
    return result;
}

static bool ReadBytes(napi_env env, napi_value value, const uint8_t **data, size_t *len) {
    bool isTyped = false;
    if (napi_is_typedarray(env, value, &isTyped) == napi_ok && isTyped) {
        napi_typedarray_type type;
        size_t length = 0;
        void *bytes = nullptr;
        napi_value arraybuffer = nullptr;
        size_t offset = 0;
        if (napi_get_typedarray_info(env, value, &type, &length, &bytes, &arraybuffer, &offset) == napi_ok) {
            if (type == napi_uint8_array || type == napi_uint8_clamped_array) {
                *data = static_cast<const uint8_t *>(bytes);
                *len = length;
                return true;
            }
            if (type == napi_int8_array) {
                *data = static_cast<const uint8_t *>(bytes);
                *len = length;
                return true;
            }
        }
    }
    bool isBuffer = false;
    if (napi_is_arraybuffer(env, value, &isBuffer) == napi_ok && isBuffer) {
        void *bytes = nullptr;
        size_t length = 0;
        if (napi_get_arraybuffer_info(env, value, &bytes, &length) == napi_ok) {
            *data = static_cast<const uint8_t *>(bytes);
            *len = length;
            return true;
        }
    }
    return false;
}

static napi_value Send(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    double session = 0;
    if (argc > 0) {
        napi_get_value_double(env, argv[0], &session);
    }
    const uint8_t *data = nullptr;
    size_t len = 0;
    bool ok = argc > 1 && ReadBytes(env, argv[1], &data, &len) &&
              concord_send(static_cast<uint64_t>(session), data, len) != 0;
    napi_value result = nullptr;
    napi_get_boolean(env, ok, &result);
    return result;
}

static napi_value CloseSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    double session = 0;
    if (argc > 0) {
        napi_get_value_double(env, argv[0], &session);
    }
    concord_close(static_cast<uint64_t>(session));
    return nullptr;
}

static napi_value AdoptFd(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t fd = -1;
    if (argc > 0) {
        napi_get_value_int32(env, argv[0], &fd);
    }
    uint64_t handle = concord_adopt_fd(fd);
    napi_value result = nullptr;
    napi_create_double(env, static_cast<double>(handle), &result);
    return result;
}

static const size_t kDiagPathMax = 512;
static const off_t kDiagMaxBytes = 256 * 1024;
static const char kDiagHex[] = "0123456789abcdef";
static char g_diag_path[kDiagPathMax] = {0};
static std::atomic<bool> g_diag_ready{false};

struct DiagBuffer {
    char data[640];
    size_t size = 0;
};

static void DiagAppend(DiagBuffer *buffer, const char *text) {
    while (*text != '\0' && buffer->size < sizeof(buffer->data)) {
        buffer->data[buffer->size++] = *text++;
    }
}

static void DiagAppendDec(DiagBuffer *buffer, unsigned int value) {
    char digits[12];
    size_t count = 0;
    do {
        digits[count++] = static_cast<char>('0' + (value % 10));
        value /= 10;
    } while (value != 0 && count < sizeof(digits));
    while (count > 0 && buffer->size < sizeof(buffer->data)) {
        buffer->data[buffer->size++] = digits[--count];
    }
}

static void DiagAppendU64(DiagBuffer *buffer, uint64_t value) {
    char digits[20];
    size_t count = 0;
    do {
        digits[count++] = static_cast<char>('0' + (value % 10));
        value /= 10;
    } while (value != 0 && count < sizeof(digits));
    while (count > 0 && buffer->size < sizeof(buffer->data)) {
        buffer->data[buffer->size++] = digits[--count];
    }
}

static void DiagAppendHex(DiagBuffer *buffer, uintptr_t value) {
    char digits[2 * sizeof(uintptr_t)];
    size_t count = 0;
    do {
        digits[count++] = kDiagHex[value & 0xf];
        value >>= 4;
    } while (value != 0 && count < sizeof(digits));
    DiagAppend(buffer, "0x");
    while (count > 0 && buffer->size < sizeof(buffer->data)) {
        buffer->data[buffer->size++] = digits[--count];
    }
}

static void WriteAll(int fd, const char *data, size_t size) {
    size_t written = 0;
    while (written < size) {
        const ssize_t count = write(fd, data + written, size - written);
        if (count <= 0) {
            if (count < 0 && errno == EINTR) {
                continue;
            }
            break;
        }
        written += static_cast<size_t>(count);
    }
}

static void DiagAppendComm(DiagBuffer *buffer) {
    const int fd = open("/proc/self/comm", O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        DiagAppend(buffer, "?");
        return;
    }
    char comm[32];
    const ssize_t length = read(fd, comm, sizeof(comm));
    close(fd);
    if (length <= 0) {
        DiagAppend(buffer, "?");
        return;
    }
    size_t end = static_cast<size_t>(length);
    while (end > 0 && (comm[end - 1] == '\n' || comm[end - 1] == '\r')) {
        end--;
    }
    for (size_t i = 0; i < end; i++) {
        const unsigned char c = static_cast<unsigned char>(comm[i]);
        if (c < 0x20 || c > 0x7e) {
            comm[i] = '_';
        }
    }
    bool hasChar = false;
    for (size_t i = 0; i < end && buffer->size < sizeof(buffer->data); i++) {
        buffer->data[buffer->size++] = comm[i];
        hasChar = true;
    }
    if (!hasChar) {
        DiagAppend(buffer, "?");
    }
}

static uintptr_t CrashPc(void *context) {
#if defined(__aarch64__)
    if (context == nullptr) {
        return 0;
    }
    const ucontext_t *ucontext = static_cast<const ucontext_t *>(context);
    return static_cast<uintptr_t>(ucontext->uc_mcontext.pc);
#else
    (void)context;
    return 0;
#endif
}

static uintptr_t CrashLr(void *context) {
#if defined(__aarch64__)
    if (context == nullptr) {
        return 0;
    }
    const ucontext_t *ucontext = static_cast<const ucontext_t *>(context);
    return static_cast<uintptr_t>(ucontext->uc_mcontext.regs[30]);
#else
    (void)context;
    return 0;
#endif
}

static void TruncateDiagIfNeeded(int fd) {
    struct stat st;
    if (fstat(fd, &st) == 0 && st.st_size > kDiagMaxBytes) {
        if (ftruncate(fd, 0) == 0) {
            lseek(fd, 0, SEEK_END);
        }
    }
}

static void CrashSignalHandler(int signalNumber, siginfo_t *info, void *context) {
    if (g_diag_ready.load(std::memory_order_acquire)) {
        const int fd = open(g_diag_path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
        if (fd >= 0) {
            TruncateDiagIfNeeded(fd);
            struct timespec now;
            uint64_t now_ms = 0;
            if (clock_gettime(CLOCK_REALTIME, &now) == 0 && now.tv_sec >= 0) {
                now_ms = static_cast<uint64_t>(now.tv_sec) * 1000ULL +
                         static_cast<uint64_t>(now.tv_nsec) / 1000000ULL;
            }
            DiagBuffer buffer;
            DiagAppend(&buffer, "[CRASH] ts=");
            DiagAppendU64(&buffer, now_ms);
            DiagAppend(&buffer, " signal=");
            DiagAppendDec(&buffer, static_cast<unsigned int>(signalNumber));
            DiagAppend(&buffer, " code=");
            DiagAppendDec(&buffer, info != nullptr ? static_cast<unsigned int>(info->si_code) : 0U);
            DiagAppend(&buffer, " addr=");
            DiagAppendHex(&buffer, info != nullptr ? reinterpret_cast<uintptr_t>(info->si_addr) : 0U);
            DiagAppend(&buffer, " pc=");
            DiagAppendHex(&buffer, CrashPc(context));
            DiagAppend(&buffer, " lr=");
            DiagAppendHex(&buffer, CrashLr(context));
            DiagAppend(&buffer, " comm=");
            DiagAppendComm(&buffer);
            DiagAppend(&buffer, "\n");
            WriteAll(fd, buffer.data, buffer.size);
            close(fd);
        }
    }
    raise(signalNumber);
    _exit(128 + signalNumber);
}

static void InstallCrashHandler(int signalNumber) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = CrashSignalHandler;
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigaction(signalNumber, &action, nullptr);
}

static napi_value InitDiagnostics(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_value result = nullptr;
    if (argc < 1) {
        napi_create_int32(env, -1, &result);
        return result;
    }
    napi_valuetype type = napi_undefined;
    napi_typeof(env, argv[0], &type);
    if (type != napi_string) {
        napi_create_int32(env, -1, &result);
        return result;
    }
    char path[kDiagPathMax];
    memset(path, 0, sizeof(path));
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argv[0], path, sizeof(path), &length) != napi_ok ||
        length == 0 || length >= sizeof(path) - 1) {
        napi_create_int32(env, -1, &result);
        return result;
    }
    g_diag_ready.store(false, std::memory_order_relaxed);
    memcpy(g_diag_path, path, length + 1);
    const int fd = open(g_diag_path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) {
        g_diag_path[0] = '\0';
        napi_create_int32(env, -1, &result);
        return result;
    }
    TruncateDiagIfNeeded(fd);
    close(fd);
    g_diag_ready.store(true, std::memory_order_release);
    InstallCrashHandler(SIGSEGV);
    InstallCrashHandler(SIGABRT);
    InstallCrashHandler(SIGBUS);
    InstallCrashHandler(SIGILL);
    InstallCrashHandler(SIGSYS);
    InstallCrashHandler(SIGFPE);
    napi_create_int32(env, 0, &result);
    return result;
}

static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlatformHost", nullptr, SetPlatformHost, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resolveProtect", nullptr, ResolveProtect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"openSession", nullptr, OpenSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"send", nullptr, Send, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeSession", nullptr, CloseSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"adoptFd", nullptr, AdoptFd, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"initDiagnostics", nullptr, InitDiagnostics, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

static napi_module coreModule = {
    1,
    0,
    nullptr,
    Init,
    "core",
    nullptr,
    {0},
};

extern "C" __attribute__((constructor)) void RegisterCoreModule(void) {
    napi_module_register(&coreModule);
}
