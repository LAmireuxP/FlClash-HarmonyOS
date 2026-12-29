#include "napi/native_api.h"

#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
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

static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlatformHost", nullptr, SetPlatformHost, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resolveProtect", nullptr, ResolveProtect, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"openSession", nullptr, OpenSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"send", nullptr, Send, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"closeSession", nullptr, CloseSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"adoptFd", nullptr, AdoptFd, nullptr, nullptr, nullptr, napi_default, nullptr},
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
