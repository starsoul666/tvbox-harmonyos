#include <napi/native_api.h>
#include <hilog/log.h>
#include "quickjs/quickjs.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "QuickJSNapi"

namespace {

using Clock = std::chrono::steady_clock;

// ---------------------------------------------------------------------------
// Base64 decoder (handles standard & URL-safe base64, ignores whitespace)
// ---------------------------------------------------------------------------
std::vector<uint8_t> base64Decode(const std::string& input) {
    static const int8_t kTable[256] = {
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,62,-1,62,-1,63,
        52,53,54,55,56,57,58,59,60,61,-1,-1,-1,-1,-1,-1,
        -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14,
        15,16,17,18,19,20,21,22,23,24,25,-1,-1,-1,-1,63,
        -1,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,
        41,42,43,44,45,46,47,48,49,50,51,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
        -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1
    };
    std::vector<uint8_t> out;
    out.reserve((input.size() * 3) / 4);
    int val = 0;
    int valb = -8;
    for (unsigned char c : input) {
        if (c == '=' || c == '\r' || c == '\n' || c == ' ' || c == '\t') {
            continue;
        }
        int8_t d = kTable[c];
        if (d == -1) {
            continue;
        }
        val = (val << 6) + d;
        valb += 6;
        if (valb >= 0) {
            out.push_back(static_cast<uint8_t>((val >> valb) & 0xFF));
            valb -= 8;
        }
    }
    return out;
}

std::string jsonEscape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    return out;
}

// ---------------------------------------------------------------------------
// Global Host Bridge (C++ worker thread <-> ArkTS main thread)
// ---------------------------------------------------------------------------
struct HostCallPayload {
    int64_t callId;
    std::string op;
    std::string payload;
};

struct SyncHostWaiter {
    std::mutex mu;
    std::condition_variable cv;
    bool done = false;
    std::string result;
};

struct AsyncCallbackTarget {
    int32_t runtimeHandle;
    int64_t callId;
};

struct PromiseResultPayload {
    napi_deferred deferred = nullptr;
    bool isError = false;
    bool isVoid = false;
    std::string value;
};

std::mutex g_bridgeMutex;
napi_threadsafe_function g_hostBridgeTsfn = nullptr;
napi_threadsafe_function g_promiseTsfn = nullptr;
std::atomic<int64_t> g_nextCallId{1};
std::unordered_map<int64_t, std::shared_ptr<SyncHostWaiter>> g_syncWaiters;
std::unordered_map<int64_t, AsyncCallbackTarget> g_asyncTargets;

void hostBridgeCallJs(napi_env env, napi_value jsCallback, void* /*context*/, void* data) {
    std::unique_ptr<HostCallPayload> req(static_cast<HostCallPayload*>(data));
    if (env == nullptr || jsCallback == nullptr) {
        return;
    }
    napi_value global = nullptr;
    napi_get_global(env, &global);

    napi_value argv[3];
    napi_create_int64(env, req->callId, &argv[0]);
    napi_create_string_utf8(env, req->op.c_str(), req->op.size(), &argv[1]);
    napi_create_string_utf8(env, req->payload.c_str(), req->payload.size(), &argv[2]);

    napi_value ignored = nullptr;
    napi_status st = napi_call_function(env, global, jsCallback, 3, argv, &ignored);
    if (st != napi_ok) {
        bool pending = false;
        napi_is_exception_pending(env, &pending);
        if (pending) {
            napi_value exc = nullptr;
            napi_get_and_clear_last_exception(env, &exc);
        }
    }
}

void promiseResolveCallJs(napi_env env, napi_value /*jsCallback*/, void* /*context*/, void* data) {
    std::unique_ptr<PromiseResultPayload> payload(static_cast<PromiseResultPayload*>(data));
    if (env == nullptr || payload->deferred == nullptr) {
        return;
    }
    if (payload->isError) {
        napi_value msg = nullptr;
        napi_value err = nullptr;
        napi_create_string_utf8(env, payload->value.c_str(), payload->value.size(), &msg);
        napi_create_error(env, nullptr, msg, &err);
        napi_reject_deferred(env, payload->deferred, err);
    } else if (payload->isVoid) {
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        napi_resolve_deferred(env, payload->deferred, undef);
    } else {
        napi_value val = nullptr;
        napi_create_string_utf8(env, payload->value.c_str(), payload->value.size(), &val);
        napi_resolve_deferred(env, payload->deferred, val);
    }
}

void resolveDeferred(napi_deferred deferred, bool isError, bool isVoid, const std::string& value) {
    napi_threadsafe_function tsfn = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_bridgeMutex);
        tsfn = g_promiseTsfn;
    }
    if (tsfn == nullptr) {
        return;
    }
    auto* payload = new PromiseResultPayload{deferred, isError, isVoid, value};
    napi_call_threadsafe_function(tsfn, payload, napi_tsfn_blocking);
}

std::string invokeHostSync(const std::string& op, const std::string& payload, int timeoutSec = 25) {
    napi_threadsafe_function tsfn = nullptr;
    int64_t callId = g_nextCallId.fetch_add(1);
    auto waiter = std::make_shared<SyncHostWaiter>();
    {
        std::lock_guard<std::mutex> lock(g_bridgeMutex);
        tsfn = g_hostBridgeTsfn;
        if (tsfn == nullptr) {
            return "";
        }
        g_syncWaiters[callId] = waiter;
    }

    auto* req = new HostCallPayload{callId, op, payload};
    if (napi_call_threadsafe_function(tsfn, req, napi_tsfn_blocking) != napi_ok) {
        delete req;
        std::lock_guard<std::mutex> lock(g_bridgeMutex);
        g_syncWaiters.erase(callId);
        return "";
    }

    std::unique_lock<std::mutex> wlock(waiter->mu);
    waiter->cv.wait_for(wlock, std::chrono::seconds(timeoutSec), [&]() { return waiter->done; });
    std::string out = waiter->result;
    {
        std::lock_guard<std::mutex> lock(g_bridgeMutex);
        g_syncWaiters.erase(callId);
    }
    return out;
}

// ---------------------------------------------------------------------------
// QuickJS Spider Runtime (single dedicated worker thread per runtime)
// ---------------------------------------------------------------------------
struct SpiderRuntime;
std::mutex g_runtimesMutex;
std::atomic<int32_t> g_nextHandle{1};
std::unordered_map<int32_t, std::shared_ptr<SpiderRuntime>> g_runtimes;

struct TimerEntry {
    int32_t id = 0;
    Clock::time_point wakeAt;
    JSValue fn = JS_UNDEFINED;
};

struct PromiseWaitState {
    bool settled = false;
    bool rejected = false;
    std::string result;
};

struct SpiderRuntime : std::enable_shared_from_this<SpiderRuntime> {
    int32_t handle = 0;
    std::string runtimeId;
    JSRuntime* rt = nullptr;
    JSContext* ctx = nullptr;

    std::thread worker;
    std::mutex queueMu;
    std::condition_variable queueCv;
    std::queue<std::function<void()>> tasks;
    std::queue<std::function<void()>> urgentCallbacks;
    std::vector<TimerEntry> timers;
    int32_t nextTimerId = 1;
    std::unordered_map<int64_t, JSValue> asyncCallbacks;

    std::atomic<bool> stopRequested{false};
    std::atomic<int64_t> taskDeadlineMs{0};

    explicit SpiderRuntime(int32_t h, std::string id) : handle(h), runtimeId(std::move(id)) {}

    void start() {
        worker = std::thread([this]() { runLoop(); });
    }

    void postTask(std::function<void()> fn) {
        {
            std::lock_guard<std::mutex> lock(queueMu);
            if (stopRequested.load()) {
                return;
            }
            tasks.push(std::move(fn));
        }
        queueCv.notify_one();
    }

    void postUrgentCallback(std::function<void()> fn) {
        {
            std::lock_guard<std::mutex> lock(queueMu);
            if (stopRequested.load()) {
                return;
            }
            urgentCallbacks.push(std::move(fn));
        }
        queueCv.notify_one();
    }

    void setDeadlineSeconds(int seconds) {
        auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
            Clock::now().time_since_epoch()).count();
        taskDeadlineMs.store(nowMs + static_cast<int64_t>(seconds) * 1000);
    }

    void clearDeadline() {
        taskDeadlineMs.store(0);
    }

    std::string getExceptionString() {
        JSValue exc = JS_GetException(ctx);
        std::string out;
        const char* str = JS_ToCString(ctx, exc);
        if (str != nullptr) {
            out = str;
            JS_FreeCString(ctx, str);
        }
        if (JS_IsObject(exc)) {
            JSValue stack = JS_GetPropertyStr(ctx, exc, "stack");
            if (!JS_IsUndefined(stack) && !JS_IsNull(stack)) {
                const char* s = JS_ToCString(ctx, stack);
                if (s != nullptr) {
                    out += "\n";
                    out += s;
                    JS_FreeCString(ctx, s);
                }
            }
            JS_FreeValue(ctx, stack);
        }
        JS_FreeValue(ctx, exc);
        return out.empty() ? "QuickJS exception" : out;
    }

    std::string jsValueToString(JSValue val) {
        if (JS_IsUndefined(val) || JS_IsNull(val)) {
            return "";
        }
        if (JS_IsString(val)) {
            const char* s = JS_ToCString(ctx, val);
            std::string out = s ? s : "";
            if (s) JS_FreeCString(ctx, s);
            return out;
        }
        if (JS_IsBool(val)) {
            return JS_ToBool(ctx, val) ? "true" : "false";
        }
        if (JS_IsNumber(val)) {
            const char* s = JS_ToCString(ctx, val);
            std::string out = s ? s : "";
            if (s) JS_FreeCString(ctx, s);
            return out;
        }
        JSValue jsonVal = JS_JSONStringify(ctx, val, JS_UNDEFINED, JS_UNDEFINED);
        if (!JS_IsException(jsonVal) && JS_IsString(jsonVal)) {
            const char* s = JS_ToCString(ctx, jsonVal);
            std::string out = s ? s : "";
            if (s) JS_FreeCString(ctx, s);
            JS_FreeValue(ctx, jsonVal);
            return out;
        }
        JS_FreeValue(ctx, jsonVal);
        const char* fallback = JS_ToCString(ctx, val);
        std::string out = fallback ? fallback : "";
        if (fallback) JS_FreeCString(ctx, fallback);
        return out;
    }

    void drainJobs() {
        JSContext* jobCtx = nullptr;
        int guard = 0;
        while (guard < 2048) {
            int err = JS_ExecutePendingJob(rt, &jobCtx);
            if (err <= 0) {
                if (err < 0) {
                    std::string msg = getExceptionString();
                    OH_LOG_Print(LOG_APP, LOG_WARN, LOG_DOMAIN, LOG_TAG,
                        "PendingJob exception: %{public}s", msg.c_str());
                }
                break;
            }
            guard++;
        }
    }

    void pumpDueTimersAndCallbacks() {
        // Run urgent async callbacks (e.g. async _http completion)
        while (true) {
            std::function<void()> cb;
            {
                std::lock_guard<std::mutex> lock(queueMu);
                if (urgentCallbacks.empty()) {
                    break;
                }
                cb = std::move(urgentCallbacks.front());
                urgentCallbacks.pop();
            }
            cb();
            drainJobs();
        }
        // Run due timers
        auto now = Clock::now();
        std::vector<JSValue> dueFns;
        for (auto it = timers.begin(); it != timers.end();) {
            if (it->wakeAt <= now) {
                dueFns.push_back(it->fn);
                it = timers.erase(it);
            } else {
                ++it;
            }
        }
        for (JSValue fn : dueFns) {
            JSValue r = JS_Call(ctx, fn, JS_UNDEFINED, 0, nullptr);
            if (JS_IsException(r)) {
                getExceptionString();
            }
            JS_FreeValue(ctx, r);
            JS_FreeValue(ctx, fn);
            drainJobs();
        }
    }

    // Awaits a JSValue if it is a Promise/thenable, pumping timers & async callbacks until settled.
    bool awaitValue(JSValue val, std::string& outStr, std::string& errStr) {
        drainJobs();
        if (JS_IsException(val)) {
            errStr = getExceptionString();
            return false;
        }
        if (!JS_IsObject(val)) {
            outStr = jsValueToString(val);
            JS_FreeValue(ctx, val);
            return true;
        }
        JSValue thenFn = JS_GetPropertyStr(ctx, val, "then");
        if (!JS_IsFunction(ctx, thenFn)) {
            JS_FreeValue(ctx, thenFn);
            outStr = jsValueToString(val);
            JS_FreeValue(ctx, val);
            return true;
        }

        // It's a Promise / thenable.
        auto state = std::make_shared<PromiseWaitState>();
        PromiseWaitState* rawState = state.get();

        // Store raw pointer in an ArrayBuffer-free JS BigInt/Int64 pair via JS_NewInt64
        JSValue ptrVal = JS_NewInt64(ctx, reinterpret_cast<int64_t>(rawState));
        JSValue onFulfill = JS_NewCFunctionData(ctx,
            [](JSContext* c, JSValueConst /*thisVal*/, int argc, JSValueConst* argv,
               int /*magic*/, JSValue* funcData) -> JSValue {
                int64_t p = 0;
                JS_ToInt64(c, &p, funcData[0]);
                auto* st = reinterpret_cast<PromiseWaitState*>(p);
                auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(c));
                if (st && !st->settled) {
                    st->settled = true;
                    st->rejected = false;
                    st->result = (argc > 0 && self) ? self->jsValueToString(argv[0]) : "";
                }
                return JS_UNDEFINED;
            }, 1, 0, 1, &ptrVal);
        JSValue onReject = JS_NewCFunctionData(ctx,
            [](JSContext* c, JSValueConst /*thisVal*/, int argc, JSValueConst* argv,
               int /*magic*/, JSValue* funcData) -> JSValue {
                int64_t p = 0;
                JS_ToInt64(c, &p, funcData[0]);
                auto* st = reinterpret_cast<PromiseWaitState*>(p);
                auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(c));
                if (st && !st->settled) {
                    st->settled = true;
                    st->rejected = true;
                    st->result = (argc > 0 && self) ? self->jsValueToString(argv[0]) : "Promise rejected";
                }
                return JS_UNDEFINED;
            }, 1, 0, 1, &ptrVal);
        JS_FreeValue(ctx, ptrVal);

        JSValue args[2] = {onFulfill, onReject};
        JSValue thenRes = JS_Call(ctx, thenFn, val, 2, args);
        JS_FreeValue(ctx, thenRes);
        JS_FreeValue(ctx, onFulfill);
        JS_FreeValue(ctx, onReject);
        JS_FreeValue(ctx, thenFn);
        JS_FreeValue(ctx, val);

        drainJobs();

        auto deadline = Clock::now() + std::chrono::seconds(28);
        while (!state->settled && !stopRequested.load() && Clock::now() < deadline) {
            pumpDueTimersAndCallbacks();
            drainJobs();
            if (state->settled) {
                break;
            }
            auto waitUntil = Clock::now() + std::chrono::milliseconds(50);
            for (const auto& t : timers) {
                if (t.wakeAt < waitUntil) {
                    waitUntil = t.wakeAt;
                }
            }
            std::unique_lock<std::mutex> lock(queueMu);
            queueCv.wait_until(lock, waitUntil, [&]() {
                return stopRequested.load() || !urgentCallbacks.empty();
            });
        }

        if (!state->settled) {
            errStr = "Spider Promise timed out";
            return false;
        }
        if (state->rejected) {
            errStr = state->result;
            return false;
        }
        outStr = state->result;
        return true;
    }

    static int interruptHandler(JSRuntime* /*rt*/, void* opaque) {
        auto* self = static_cast<SpiderRuntime*>(opaque);
        if (!self) return 0;
        if (self->stopRequested.load()) return 1;
        int64_t dl = self->taskDeadlineMs.load();
        if (dl > 0) {
            auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                Clock::now().time_since_epoch()).count();
            if (nowMs > dl) {
                return 1;
            }
        }
        return 0;
    }

    static char* moduleNormalize(JSContext* ctx, const char* baseName, const char* name, void* /*opaque*/) {
        std::string n = name ? name : "";
        if (n.rfind("http://", 0) == 0 || n.rfind("https://", 0) == 0 ||
            n.rfind("assets://", 0) == 0 || n.rfind("clan://", 0) == 0 ||
            n.rfind("file://", 0) == 0 || n.rfind("js/lib/", 0) == 0) {
            return js_strdup(ctx, n.c_str());
        }
        std::string b = baseName ? baseName : "";
        if ((n.rfind("./", 0) == 0 || n.rfind("../", 0) == 0) && !b.empty()) {
            size_t queryPos = b.find('?');
            if (queryPos != std::string::npos) {
                b = b.substr(0, queryPos);
            }
            size_t slash = b.rfind('/');
            std::string dir = (slash == std::string::npos) ? "" : b.substr(0, slash + 1);
            std::string rel = n;
            while (rel.rfind("./", 0) == 0) {
                rel = rel.substr(2);
            }
            while (rel.rfind("../", 0) == 0) {
                rel = rel.substr(3);
                if (dir.size() > 1 && dir.back() == '/') {
                    dir.pop_back();
                }
                size_t p = dir.rfind('/');
                if (p != std::string::npos) {
                    dir = dir.substr(0, p + 1);
                } else {
                    dir.clear();
                }
            }
            std::string joined = dir + rel;
            return js_strdup(ctx, joined.c_str());
        }
        return js_strdup(ctx, n.c_str());
    }

    static JSModuleDef* moduleLoader(JSContext* ctx, const char* moduleName, void* opaque) {
        auto* self = static_cast<SpiderRuntime*>(opaque);
        std::string mName = moduleName ? moduleName : "";
        std::string payload = "{\"runtimeId\":\"" + jsonEscape(self ? self->runtimeId : "") +
                              "\",\"name\":\"" + jsonEscape(mName) + "\"}";
        std::string response = invokeHostSync("loadModule", payload, 25);

        if (response.rfind("B64:", 0) == 0) {
            std::vector<uint8_t> bytes = base64Decode(response.substr(4));
            if (bytes.empty()) {
                JS_ThrowReferenceError(ctx, "Empty bytecode module: %s", mName.c_str());
                return nullptr;
            }
            JSValue obj = JS_ReadObject(ctx, bytes.data(), bytes.size(), JS_READ_OBJ_BYTECODE);
            if (JS_IsException(obj)) {
                return nullptr;
            }
            if (JS_VALUE_GET_TAG(obj) == JS_TAG_MODULE) {
                return static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(obj));
            }
            JS_FreeValue(ctx, obj);
            JS_ThrowReferenceError(ctx, "Bytecode is not a module: %s", mName.c_str());
            return nullptr;
        }

        std::string source;
        if (response.rfind("SRC:", 0) == 0) {
            source = response.substr(4);
        } else if (response.rfind("EMPTY:", 0) == 0) {
            source = "";
        } else {
            source = response;
        }

        JSValue funcVal = JS_Eval(ctx, source.c_str(), source.size(), mName.c_str(),
                                  JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
        if (JS_IsException(funcVal)) {
            return nullptr;
        }
        auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(funcVal));
        JS_FreeValue(ctx, funcVal);
        return m;
    }

    static JSValue jsHostCallSync(JSContext* ctx, JSValueConst /*thisVal*/, int argc, JSValueConst* argv) {
        if (argc < 1) {
            return JS_NewString(ctx, "");
        }
        const char* op = JS_ToCString(ctx, argv[0]);
        const char* payload = argc >= 2 ? JS_ToCString(ctx, argv[1]) : nullptr;
        std::string opStr = op ? op : "";
        std::string payloadStr = payload ? payload : "";
        if (op) JS_FreeCString(ctx, op);
        if (payload) JS_FreeCString(ctx, payload);

        std::string res = invokeHostSync(opStr, payloadStr, 25);
        return JS_NewStringLen(ctx, res.c_str(), res.size());
    }

    static JSValue jsHostCallAsync(JSContext* ctx, JSValueConst /*thisVal*/, int argc, JSValueConst* argv) {
        auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(ctx));
        if (!self || argc < 3 || !JS_IsFunction(ctx, argv[2])) {
            return JS_UNDEFINED;
        }
        const char* op = JS_ToCString(ctx, argv[0]);
        const char* payload = JS_ToCString(ctx, argv[1]);
        std::string opStr = op ? op : "";
        std::string payloadStr = payload ? payload : "";
        if (op) JS_FreeCString(ctx, op);
        if (payload) JS_FreeCString(ctx, payload);

        int64_t callId = g_nextCallId.fetch_add(1);
        self->asyncCallbacks[callId] = JS_DupValue(ctx, argv[2]);

        napi_threadsafe_function tsfn = nullptr;
        {
            std::lock_guard<std::mutex> lock(g_bridgeMutex);
            tsfn = g_hostBridgeTsfn;
            if (tsfn != nullptr) {
                g_asyncTargets[callId] = AsyncCallbackTarget{self->handle, callId};
            }
        }
        if (tsfn != nullptr) {
            auto* req = new HostCallPayload{callId, opStr, payloadStr};
            if (napi_call_threadsafe_function(tsfn, req, napi_tsfn_blocking) != napi_ok) {
                delete req;
            }
        }
        return JS_NewInt64(ctx, callId);
    }

    static JSValue jsSetTimeout(JSContext* ctx, JSValueConst /*thisVal*/, int argc, JSValueConst* argv) {
        auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(ctx));
        if (!self || argc < 1 || !JS_IsFunction(ctx, argv[0])) {
            return JS_NewInt32(ctx, 0);
        }
        int32_t delayMs = 0;
        if (argc >= 2) {
            JS_ToInt32(ctx, &delayMs, argv[1]);
        }
        if (delayMs < 0) delayMs = 0;
        int32_t tid = self->nextTimerId++;
        TimerEntry entry;
        entry.id = tid;
        entry.wakeAt = Clock::now() + std::chrono::milliseconds(delayMs);
        entry.fn = JS_DupValue(ctx, argv[0]);
        self->timers.push_back(entry);
        return JS_NewInt32(ctx, tid);
    }

    static JSValue jsClearTimeout(JSContext* ctx, JSValueConst /*thisVal*/, int argc, JSValueConst* argv) {
        auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(ctx));
        if (!self || argc < 1) {
            return JS_UNDEFINED;
        }
        int32_t tid = 0;
        JS_ToInt32(ctx, &tid, argv[0]);
        for (auto it = self->timers.begin(); it != self->timers.end(); ++it) {
            if (it->id == tid) {
                JS_FreeValue(ctx, it->fn);
                self->timers.erase(it);
                break;
            }
        }
        return JS_UNDEFINED;
    }

    static JSValue jsConsoleLog(JSContext* ctx, JSValueConst /*thisVal*/, int argc, JSValueConst* argv, int magic) {
        auto* self = static_cast<SpiderRuntime*>(JS_GetContextOpaque(ctx));
        std::string msg;
        for (int i = 0; i < argc; i++) {
            if (i > 0) msg += " ";
            if (self) {
                msg += self->jsValueToString(argv[i]);
            }
        }
        LogLevel level = magic == 2 ? LOG_ERROR : (magic == 1 ? LOG_WARN : LOG_INFO);
        OH_LOG_Print(LOG_APP, level, LOG_DOMAIN, LOG_TAG, "[JS] %{public}s", msg.c_str());
        return JS_UNDEFINED;
    }

    void initContext() {
        rt = JS_NewRuntime();
        JS_SetMemoryLimit(rt, 128 * 1024 * 1024);
        JS_SetMaxStackSize(rt, 4 * 1024 * 1024);
        JS_SetInterruptHandler(rt, &SpiderRuntime::interruptHandler, this);
        JS_SetModuleLoaderFunc(rt, &SpiderRuntime::moduleNormalize, &SpiderRuntime::moduleLoader, this);

        ctx = JS_NewContext(rt);
        JS_SetContextOpaque(ctx, this);

        JSValue global = JS_GetGlobalObject(ctx);
        JS_SetPropertyStr(ctx, global, "__hostCallSync",
                          JS_NewCFunction(ctx, &SpiderRuntime::jsHostCallSync, "__hostCallSync", 2));
        JS_SetPropertyStr(ctx, global, "__hostCallAsync",
                          JS_NewCFunction(ctx, &SpiderRuntime::jsHostCallAsync, "__hostCallAsync", 3));
        JS_SetPropertyStr(ctx, global, "setTimeout",
                          JS_NewCFunction(ctx, &SpiderRuntime::jsSetTimeout, "setTimeout", 2));
        JS_SetPropertyStr(ctx, global, "clearTimeout",
                          JS_NewCFunction(ctx, &SpiderRuntime::jsClearTimeout, "clearTimeout", 1));

        JSValue consoleObj = JS_NewObject(ctx);
        JS_SetPropertyStr(ctx, consoleObj, "log",
                          JS_NewCFunctionMagic(ctx, &SpiderRuntime::jsConsoleLog, "log", 1, JS_CFUNC_generic_magic, 0));
        JS_SetPropertyStr(ctx, consoleObj, "info",
                          JS_NewCFunctionMagic(ctx, &SpiderRuntime::jsConsoleLog, "info", 1, JS_CFUNC_generic_magic, 0));
        JS_SetPropertyStr(ctx, consoleObj, "warn",
                          JS_NewCFunctionMagic(ctx, &SpiderRuntime::jsConsoleLog, "warn", 1, JS_CFUNC_generic_magic, 1));
        JS_SetPropertyStr(ctx, consoleObj, "error",
                          JS_NewCFunctionMagic(ctx, &SpiderRuntime::jsConsoleLog, "error", 1, JS_CFUNC_generic_magic, 2));
        JS_SetPropertyStr(ctx, global, "console", consoleObj);
        JS_FreeValue(ctx, global);
    }

    void cleanupContext() {
        for (auto& t : timers) {
            JS_FreeValue(ctx, t.fn);
        }
        timers.clear();
        for (auto& kv : asyncCallbacks) {
            JS_FreeValue(ctx, kv.second);
        }
        asyncCallbacks.clear();
        if (ctx != nullptr) {
            JS_FreeContext(ctx);
            ctx = nullptr;
        }
        if (rt != nullptr) {
            JS_FreeRuntime(rt);
            rt = nullptr;
        }
    }

    void runLoop() {
        initContext();
        while (!stopRequested.load()) {
            pumpDueTimersAndCallbacks();

            std::function<void()> task;
            {
                std::unique_lock<std::mutex> lock(queueMu);
                if (tasks.empty() && urgentCallbacks.empty()) {
                    if (timers.empty()) {
                        queueCv.wait(lock, [&]() {
                            return stopRequested.load() || !tasks.empty() || !urgentCallbacks.empty();
                        });
                    } else {
                        auto nextWake = timers[0].wakeAt;
                        for (const auto& t : timers) {
                            if (t.wakeAt < nextWake) nextWake = t.wakeAt;
                        }
                        queueCv.wait_until(lock, nextWake, [&]() {
                            return stopRequested.load() || !tasks.empty() || !urgentCallbacks.empty();
                        });
                    }
                }
                if (stopRequested.load()) {
                    break;
                }
                if (!tasks.empty()) {
                    task = std::move(tasks.front());
                    tasks.pop();
                }
            }
            if (task) {
                task();
                drainJobs();
            }
        }
        cleanupContext();
    }
};

// ---------------------------------------------------------------------------
// NAPI Helpers
// ---------------------------------------------------------------------------
std::string napiToString(napi_env env, napi_value val) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, val, nullptr, 0, &len) != napi_ok) {
        return "";
    }
    std::string out(len, '\0');
    size_t copied = 0;
    napi_get_value_string_utf8(env, val, &out[0], len + 1, &copied);
    out.resize(copied);
    return out;
}

std::shared_ptr<SpiderRuntime> findRuntime(int32_t handle) {
    std::lock_guard<std::mutex> lock(g_runtimesMutex);
    auto it = g_runtimes.find(handle);
    return it == g_runtimes.end() ? nullptr : it->second;
}

void ensurePromiseTsfn(napi_env env) {
    std::lock_guard<std::mutex> lock(g_bridgeMutex);
    if (g_promiseTsfn == nullptr) {
        napi_value resName = nullptr;
        napi_create_string_utf8(env, "QuickJSPromiseResolver", NAPI_AUTO_LENGTH, &resName);
        napi_create_threadsafe_function(
            env, nullptr, nullptr, resName, 0, 1, nullptr, nullptr, nullptr,
            promiseResolveCallJs, &g_promiseTsfn);
    }
}

// ---------------------------------------------------------------------------
// Exported NAPI Functions
// ---------------------------------------------------------------------------
napi_value NapiSetHostBridge(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    ensurePromiseTsfn(env);
    if (argc < 1) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(g_bridgeMutex);
    if (g_hostBridgeTsfn != nullptr) {
        napi_release_threadsafe_function(g_hostBridgeTsfn, napi_tsfn_release);
        g_hostBridgeTsfn = nullptr;
    }
    napi_value resName = nullptr;
    napi_create_string_utf8(env, "QuickJSHostBridge", NAPI_AUTO_LENGTH, &resName);
    napi_create_threadsafe_function(
        env, argv[0], nullptr, resName, 0, 1, nullptr, nullptr, nullptr,
        hostBridgeCallJs, &g_hostBridgeTsfn);
    return nullptr;
}

napi_value NapiResolveHostCall(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 2) {
        return nullptr;
    }
    int64_t callId = 0;
    napi_get_value_int64(env, argv[0], &callId);
    std::string result = napiToString(env, argv[1]);

    std::shared_ptr<SyncHostWaiter> waiter;
    bool isAsync = false;
    AsyncCallbackTarget asyncTarget{0, 0};
    {
        std::lock_guard<std::mutex> lock(g_bridgeMutex);
        auto it = g_syncWaiters.find(callId);
        if (it != g_syncWaiters.end()) {
            waiter = it->second;
        } else {
            auto ait = g_asyncTargets.find(callId);
            if (ait != g_asyncTargets.end()) {
                isAsync = true;
                asyncTarget = ait->second;
                g_asyncTargets.erase(ait);
            }
        }
    }

    if (waiter) {
        {
            std::lock_guard<std::mutex> wlock(waiter->mu);
            waiter->result = std::move(result);
            waiter->done = true;
        }
        waiter->cv.notify_one();
    } else if (isAsync) {
        auto rt = findRuntime(asyncTarget.runtimeHandle);
        if (rt) {
            rt->postUrgentCallback([rt, callId, res = std::move(result)]() {
                auto it = rt->asyncCallbacks.find(callId);
                if (it == rt->asyncCallbacks.end()) {
                    return;
                }
                JSValue fn = it->second;
                rt->asyncCallbacks.erase(it);
                JSValue arg = JS_NewStringLen(rt->ctx, res.c_str(), res.size());
                JSValue r = JS_Call(rt->ctx, fn, JS_UNDEFINED, 1, &arg);
                if (JS_IsException(r)) {
                    rt->getExceptionString();
                }
                JS_FreeValue(rt->ctx, r);
                JS_FreeValue(rt->ctx, arg);
                JS_FreeValue(rt->ctx, fn);
            });
        }
    }
    return nullptr;
}

napi_value NapiCreateRuntime(napi_env env, napi_callback_info info) {
    ensurePromiseTsfn(env);
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string runtimeId = argc >= 1 ? napiToString(env, argv[0]) : "spider";

    int32_t handle = g_nextHandle.fetch_add(1);
    auto rt = std::make_shared<SpiderRuntime>(handle, runtimeId);
    {
        std::lock_guard<std::mutex> lock(g_runtimesMutex);
        g_runtimes[handle] = rt;
    }
    rt->start();

    napi_value out = nullptr;
    napi_create_int32(env, handle, &out);
    return out;
}

napi_value NapiEvalCode(napi_env env, napi_callback_info info) {
    ensurePromiseTsfn(env);
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    if (argc < 4) {
        resolveDeferred(deferred, true, false, "evalCode expects 4 arguments");
        return promise;
    }

    int32_t handle = 0;
    napi_get_value_int32(env, argv[0], &handle);
    std::string code = napiToString(env, argv[1]);
    std::string filename = napiToString(env, argv[2]);
    bool isModule = false;
    napi_get_value_bool(env, argv[3], &isModule);

    auto rt = findRuntime(handle);
    if (!rt) {
        resolveDeferred(deferred, true, false, "QuickJS runtime not found");
        return promise;
    }

    rt->postTask([rt, deferred, code = std::move(code), filename = std::move(filename), isModule]() {
        rt->setDeadlineSeconds(30);
        int flags = isModule ? JS_EVAL_TYPE_MODULE : JS_EVAL_TYPE_GLOBAL;
        JSValue val = JS_Eval(rt->ctx, code.c_str(), code.size(), filename.c_str(), flags);
        std::string outStr;
        std::string errStr;
        bool ok = rt->awaitValue(val, outStr, errStr);
        rt->clearDeadline();
        if (ok) {
            resolveDeferred(deferred, false, false, outStr);
        } else {
            resolveDeferred(deferred, true, false, errStr);
        }
    });
    return promise;
}

napi_value NapiEvalBytecode(napi_env env, napi_callback_info info) {
    ensurePromiseTsfn(env);
    size_t argc = 3;
    napi_value argv[3];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    if (argc < 3) {
        resolveDeferred(deferred, true, false, "evalBytecode expects 3 arguments");
        return promise;
    }

    int32_t handle = 0;
    napi_get_value_int32(env, argv[0], &handle);
    void* dataPtr = nullptr;
    size_t byteLen = 0;
    napi_get_arraybuffer_info(env, argv[1], &dataPtr, &byteLen);
    std::vector<uint8_t> bytes;
    if (dataPtr != nullptr && byteLen > 0) {
        const auto* p = static_cast<const uint8_t*>(dataPtr);
        bytes.assign(p, p + byteLen);
    }

    auto rt = findRuntime(handle);
    if (!rt) {
        resolveDeferred(deferred, true, false, "QuickJS runtime not found");
        return promise;
    }

    rt->postTask([rt, deferred, bytes = std::move(bytes)]() {
        rt->setDeadlineSeconds(30);
        JSValue obj = JS_ReadObject(rt->ctx, bytes.data(), bytes.size(), JS_READ_OBJ_BYTECODE);
        if (JS_IsException(obj)) {
            std::string err = rt->getExceptionString();
            rt->clearDeadline();
            resolveDeferred(deferred, true, false, err);
            return;
        }
        if (JS_VALUE_GET_TAG(obj) == JS_TAG_MODULE) {
            if (JS_ResolveModule(rt->ctx, obj) < 0) {
                JS_FreeValue(rt->ctx, obj);
                std::string err = rt->getExceptionString();
                rt->clearDeadline();
                resolveDeferred(deferred, true, false, err);
                return;
            }
        }
        JSValue val = JS_EvalFunction(rt->ctx, obj);
        std::string outStr;
        std::string errStr;
        bool ok = rt->awaitValue(val, outStr, errStr);
        rt->clearDeadline();
        if (ok) {
            resolveDeferred(deferred, false, false, outStr);
        } else {
            resolveDeferred(deferred, true, false, errStr);
        }
    });
    return promise;
}

napi_value NapiCallMethod(napi_env env, napi_callback_info info) {
    ensurePromiseTsfn(env);
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    if (argc < 4) {
        resolveDeferred(deferred, true, false, "callMethod expects 4 arguments");
        return promise;
    }

    int32_t handle = 0;
    napi_get_value_int32(env, argv[0], &handle);
    std::string objKey = napiToString(env, argv[1]);
    std::string methodName = napiToString(env, argv[2]);
    std::string argsJson = napiToString(env, argv[3]);

    auto rt = findRuntime(handle);
    if (!rt) {
        resolveDeferred(deferred, true, false, "QuickJS runtime not found");
        return promise;
    }

    rt->postTask([rt, deferred, objKey = std::move(objKey), methodName = std::move(methodName),
                  argsJson = std::move(argsJson)]() {
        rt->setDeadlineSeconds(30);
        JSValue global = JS_GetGlobalObject(rt->ctx);
        JSValue targetObj = JS_GetPropertyStr(rt->ctx, global, objKey.c_str());
        JS_FreeValue(rt->ctx, global);

        if (JS_IsUndefined(targetObj) || JS_IsNull(targetObj)) {
            JS_FreeValue(rt->ctx, targetObj);
            rt->clearDeadline();
            resolveDeferred(deferred, true, false, "Spider object not found: " + objKey);
            return;
        }

        JSValue fn = JS_GetPropertyStr(rt->ctx, targetObj, methodName.c_str());
        if (!JS_IsFunction(rt->ctx, fn)) {
            JS_FreeValue(rt->ctx, fn);
            JS_FreeValue(rt->ctx, targetObj);
            rt->clearDeadline();
            resolveDeferred(deferred, false, false, "");
            return;
        }

        JSValue parsedArgs = JS_ParseJSON(rt->ctx, argsJson.c_str(), argsJson.size(), "<args>");
        std::vector<JSValue> callArgs;
        if (!JS_IsException(parsedArgs) && JS_IsArray(rt->ctx, parsedArgs)) {
            JSValue lenVal = JS_GetPropertyStr(rt->ctx, parsedArgs, "length");
            uint32_t len = 0;
            JS_ToUint32(rt->ctx, &len, lenVal);
            JS_FreeValue(rt->ctx, lenVal);
            callArgs.reserve(len);
            for (uint32_t i = 0; i < len; i++) {
                callArgs.push_back(JS_GetPropertyUint32(rt->ctx, parsedArgs, i));
            }
        }
        JS_FreeValue(rt->ctx, parsedArgs);

        JSValue res = JS_Call(rt->ctx, fn, targetObj,
                              static_cast<int>(callArgs.size()),
                              callArgs.empty() ? nullptr : callArgs.data());
        for (JSValue a : callArgs) {
            JS_FreeValue(rt->ctx, a);
        }
        JS_FreeValue(rt->ctx, fn);
        JS_FreeValue(rt->ctx, targetObj);

        std::string outStr;
        std::string errStr;
        bool ok = rt->awaitValue(res, outStr, errStr);
        rt->clearDeadline();
        if (ok) {
            resolveDeferred(deferred, false, false, outStr);
        } else {
            resolveDeferred(deferred, true, false, errStr);
        }
    });
    return promise;
}

napi_value NapiDestroyRuntime(napi_env env, napi_callback_info info) {
    ensurePromiseTsfn(env);
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    napi_create_promise(env, &deferred, &promise);

    int32_t handle = 0;
    if (argc >= 1) {
        napi_get_value_int32(env, argv[0], &handle);
    }

    std::shared_ptr<SpiderRuntime> rt;
    {
        std::lock_guard<std::mutex> lock(g_runtimesMutex);
        auto it = g_runtimes.find(handle);
        if (it != g_runtimes.end()) {
            rt = it->second;
            g_runtimes.erase(it);
        }
    }

    if (!rt) {
        resolveDeferred(deferred, false, true, "");
        return promise;
    }

    rt->stopRequested.store(true);
    rt->queueCv.notify_all();
    std::thread([rt, deferred]() {
        if (rt->worker.joinable()) {
            rt->worker.join();
        }
        resolveDeferred(deferred, false, true, "");
    }).detach();
    return promise;
}

napi_value InitModule(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"setHostBridge", nullptr, NapiSetHostBridge, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resolveHostCall", nullptr, NapiResolveHostCall, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"createRuntime", nullptr, NapiCreateRuntime, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"evalCode", nullptr, NapiEvalCode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"evalBytecode", nullptr, NapiEvalBytecode, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"callMethod", nullptr, NapiCallMethod, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"destroyRuntime", nullptr, NapiDestroyRuntime, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module g_quickjsModule = {
    1,
    0,
    nullptr,
    InitModule,
    "quickjs_napi",
    nullptr,
    {0}
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterQuickjsNapiModule(void) {
    napi_module_register(&g_quickjsModule);
}
