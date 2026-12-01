#include "bridge/go_probe.h"

#include <dlfcn.h>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <string>

#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "GoProbe"

#define GP_LOGI(fmt, ...) OH_LOG_Print(LOG_APP, LOG_INFO, LOG_DOMAIN, LOG_TAG, fmt, ##__VA_ARGS__)
#define GP_LOGE(fmt, ...) OH_LOG_Print(LOG_APP, LOG_ERROR, LOG_DOMAIN, LOG_TAG, fmt, ##__VA_ARGS__)

namespace gobridge {

namespace {

const char* kDbgLogDir = "/data/storage/el2/base/files";

static const std::string& DebugLogPath()
{
    static const std::string path =
        std::string(kDbgLogDir) + "/go_dbg_" + std::to_string(::getpid()) + ".log";
    return path;
}

static void RedirectStderrToDebugLog()
{
    static bool redirected = false;
    if (redirected) {
        return;
    }
    const std::string& path = DebugLogPath();
    int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        GP_LOGE("stderr 重定向失败(%{public}s): %{public}s", path.c_str(), std::strerror(errno));
        return;
    }
    ::dup2(fd, 2);
    if (fd != 2) {
        ::close(fd);
    }
    redirected = true;
    GP_LOGI("Go 核心日志文件: %{public}s", path.c_str());
}

static void DumpDebugLog()
{
    std::string best;
    time_t bestTime = 0;
    DIR* dir = ::opendir(kDbgLogDir);
    if (dir == nullptr) {
        return;
    }
    const std::string self = DebugLogPath();
    while (struct dirent* ent = ::readdir(dir)) {
        std::string name = ent->d_name;
        if (name.rfind("go_dbg_", 0) != 0 || name.rfind(".log") != name.size() - 4) {
            continue;
        }
        std::string full = std::string(kDbgLogDir) + "/" + name;
        if (full == self) {
            continue;
        }
        struct stat st = {};
        if (::stat(full.c_str(), &st) != 0) {
            continue;
        }
        if (st.st_mtime >= bestTime) {
            bestTime = st.st_mtime;
            best = full;
        }
    }
    ::closedir(dir);
    if (best.empty()) {
        return;
    }

    FILE* f = std::fopen(best.c_str(), "rb");
    if (f == nullptr) {
        return;
    }
    const long long kTailBytes = 192 * 1024;
    long long total = 0;
    if (std::fseek(f, 0, SEEK_END) == 0) {
        total = static_cast<long long>(std::ftell(f));
    }
    long long start = (total > kTailBytes) ? (total - kTailBytes) : 0;
    if (std::fseek(f, static_cast<long>(start), SEEK_SET) != 0) {
        std::fclose(f);
        return;
    }
    std::string all;
    char buf[512];
    size_t n = 0;
    while ((n = std::fread(buf, 1, sizeof(buf), f)) > 0) {
        all.append(buf, n);
    }
    std::fclose(f);
    if (start > 0) {
        size_t firstNl = all.find('\n');
        if (firstNl == std::string::npos) {
            return;
        }
        all.erase(0, firstNl + 1);
    }
    if (all.empty()) {
        return;
    }
    GP_LOGI("上次运行日志尾部 %{public}s (共 %lld 字节, 回放尾部 %zu 字节):", best.c_str(), total, all.size());

    const size_t kKeepLines = 110;
    std::string keep[kKeepLines];
    size_t kept = 0;
    size_t pos = 0;
    while (pos < all.size()) {
        size_t nl = all.find('\n', pos);
        if (nl == std::string::npos) {
            nl = all.size();
        }
        std::string line = all.substr(pos, nl - pos);
        pos = nl + 1;
        if (line.empty()) {
            continue;
        }
        if (line.size() > 320) {
            line.resize(320);
        }
        keep[kept % kKeepLines] = std::move(line);
        kept++;
    }
    size_t emit = kept < kKeepLines ? kept : kKeepLines;
    for (size_t i = 0; i < emit; i++) {
        GP_LOGI("[dbg] %{public}s", keep[(kept - emit + i) % kKeepLines].c_str());
    }
}

napi_value MakeString(napi_env env, const std::string& s)
{
    napi_value result = nullptr;
    napi_create_string_utf8(env, s.c_str(), NAPI_AUTO_LENGTH, &result);
    return result;
}

} // namespace

std::string ArgString(napi_env env, napi_value v)
{
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) {
        return "";
    }
    std::string s(len, '\0');
    napi_get_value_string_utf8(env, v, s.data(), len + 1, &len);
    return s;
}

int32_t ArgInt(napi_env env, napi_value v)
{
    int32_t i = 0;
    napi_get_value_int32(env, v, &i);
    return i;
}

// ==================== ArkMesh Go 核心 ====================
typedef char* (*CoreSelfTestFn)();
typedef char* (*CoreNetCheckFn)(char* host);
typedef char* (*CoreIfProbeFn)();
typedef char* (*CoreControlUpFn)(char* controlURL, char* authKey, char* hostname, char* stateDir, char* exitNode);
typedef char* (*CoreControlUpWithTunFn)(char* controlURL, char* authKey, char* hostname, char* stateDir,
                                        char* exitNode, int fd, int mtu);
typedef char* (*CoreControlStatusFn)();
typedef char* (*CorePingPeersFn)(char* type);
typedef char* (*CoreDnsProbeFn)(char* name, int timeoutMs);
typedef void (*CoreControlDownFn)();
typedef char* (*CoreAttachTunFn)(int fd, int mtu);
typedef void (*CoreFreeFn)(char* p);

void* g_coreHandle = nullptr;
CoreSelfTestFn g_coreSelfTest = nullptr;
CoreNetCheckFn g_coreNetCheck = nullptr;
CoreIfProbeFn g_coreIfProbe = nullptr;
CoreControlUpFn g_coreControlUp = nullptr;
CoreControlUpWithTunFn g_coreControlUpWithTun = nullptr;
CoreControlStatusFn g_coreControlStatus = nullptr;
CorePingPeersFn g_corePingPeers = nullptr;
CoreDnsProbeFn g_coreDnsProbe = nullptr;
CoreControlDownFn g_coreControlDown = nullptr;
CoreAttachTunFn g_coreAttachTun = nullptr;
CoreFreeFn g_coreFree = nullptr;

std::string EnsureCoreLoaded()
{
    if (g_coreHandle != nullptr) {
        return "";
    }
    DumpDebugLog();
    RedirectStderrToDebugLog();
    GP_LOGI("dlopen 开始: libarkmesh_core.so");
    dlerror();
    g_coreHandle = dlopen("libarkmesh_core.so", RTLD_NOW | RTLD_GLOBAL);
    GP_LOGI("dlopen(libarkmesh_core.so) 返回: handle=%{public}s",
            (g_coreHandle != nullptr ? "ok" : "null"));
    if (g_coreHandle == nullptr) {
        const char* err = dlerror();
        return std::string("dlopen 失败: ") + (err != nullptr ? err : "unknown");
    }
    g_coreSelfTest = reinterpret_cast<CoreSelfTestFn>(dlsym(g_coreHandle, "ArkMeshSelfTest"));
    g_coreNetCheck = reinterpret_cast<CoreNetCheckFn>(dlsym(g_coreHandle, "ArkMeshNetCheck"));
    g_coreIfProbe = reinterpret_cast<CoreIfProbeFn>(dlsym(g_coreHandle, "ArkMeshIfProbe"));
    g_coreControlUp = reinterpret_cast<CoreControlUpFn>(dlsym(g_coreHandle, "ArkMeshControlUp"));
    g_coreControlUpWithTun = reinterpret_cast<CoreControlUpWithTunFn>(dlsym(g_coreHandle, "ArkMeshControlUpWithTun"));
    g_coreControlStatus = reinterpret_cast<CoreControlStatusFn>(dlsym(g_coreHandle, "ArkMeshControlStatus"));
    g_corePingPeers = reinterpret_cast<CorePingPeersFn>(dlsym(g_coreHandle, "ArkMeshPingPeers"));
    g_coreDnsProbe = reinterpret_cast<CoreDnsProbeFn>(dlsym(g_coreHandle, "ArkMeshDnsProbe"));
    g_coreControlDown = reinterpret_cast<CoreControlDownFn>(dlsym(g_coreHandle, "ArkMeshControlDown"));
    g_coreAttachTun = reinterpret_cast<CoreAttachTunFn>(dlsym(g_coreHandle, "ArkMeshAttachTun"));
    g_coreFree = reinterpret_cast<CoreFreeFn>(dlsym(g_coreHandle, "ArkMeshFree"));
    if (g_coreSelfTest == nullptr || g_coreNetCheck == nullptr || g_coreFree == nullptr) {
        return "符号解析失败: ArkMeshSelfTest/ArkMeshNetCheck/ArkMeshFree 不完整";
    }
    return "";
}

// Go 返回的字符串必须由核心库的 ArkMeshFree 释放。
std::string TakeCoreString(char* s)
{
    if (s == nullptr) {
        return "(Go 返回空指针)";
    }
    std::string out(s);
    g_coreFree(s);
    return out;
}

// ==================== 异步探针包装 ====================
struct ProbeTask {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int kind = 0; // 0=自检 1=网络检测 2=接口探测
    std::string host;
    std::string result;
};

void ProbeExecute(napi_env /*env*/, void* data)
{
    // NAPI worker 线程中不得调用 napi_* API。
    ProbeTask* task = static_cast<ProbeTask*>(data);
    switch (task->kind) {
    case 0:
        task->result = "核心加载成功 | " + TakeCoreString(g_coreSelfTest());
        break;
    case 1:
        task->result = TakeCoreString(g_coreNetCheck(const_cast<char*>(task->host.c_str())));
        break;
    case 2:
        if (g_coreIfProbe == nullptr) {
            task->result = "ERR 该核心未导出 ArkMeshIfProbe(需重新编译)";
            break;
        }
        task->result = TakeCoreString(g_coreIfProbe());
        break;
    default:
        task->result = "ERR 未知探针类型";
        break;
    }
    GP_LOGI("异步探针 kind=%{public}d 完成: %{public}s", task->kind, task->result.c_str());
}

void ProbeComplete(napi_env env, napi_status status, void* data)
{
    ProbeTask* task = static_cast<ProbeTask*>(data);
    std::string out = task->result;
    if (status != napi_ok) {
        out = "ERR 异步探针未完成(status=" + std::to_string(static_cast<int>(status)) + ")";
    }
    napi_value value = nullptr;
    napi_create_string_utf8(env, out.c_str(), NAPI_AUTO_LENGTH, &value);
    napi_resolve_deferred(env, task->deferred, value);
    napi_delete_async_work(env, task->work);
    delete task;
}

// 参数错误也返回已兑现的 Promise<string>。
napi_value ResolvedPromise(napi_env env, const std::string& s)
{
    napi_value promise = nullptr;
    napi_deferred deferred = nullptr;
    if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
        return MakeString(env, s);
    }
    napi_value value = nullptr;
    napi_create_string_utf8(env, s.c_str(), NAPI_AUTO_LENGTH, &value);
    napi_resolve_deferred(env, deferred, value);
    return promise;
}

napi_value StartProbeAsync(napi_env env, int kind, const std::string& host)
{
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        GP_LOGE("Go 核心加载失败: %{public}s", err.c_str());
        return ResolvedPromise(env, "ERR " + err);
    }
    napi_value promise = nullptr;
    napi_deferred deferred = nullptr;
    if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
        return MakeString(env, "ERR 创建 Promise 失败");
    }
    ProbeTask* task = new ProbeTask();
    task->deferred = deferred;
    task->kind = kind;
    task->host = host;
    napi_value resourceName = nullptr;
    napi_create_string_utf8(env, "ArkMeshProbe", NAPI_AUTO_LENGTH, &resourceName);
    if (napi_create_async_work(env, nullptr, resourceName, ProbeExecute, ProbeComplete, task,
                               &task->work) != napi_ok) {
        napi_value value = nullptr;
        napi_create_string_utf8(env, "ERR 创建异步任务失败", NAPI_AUTO_LENGTH, &value);
        napi_resolve_deferred(env, deferred, value);
        delete task;
        return promise;
    }
    if (napi_queue_async_work(env, task->work) != napi_ok) {
        napi_delete_async_work(env, task->work);
        napi_value value = nullptr;
        napi_create_string_utf8(env, "ERR 排入异步任务失败", NAPI_AUTO_LENGTH, &value);
        napi_resolve_deferred(env, deferred, value);
        delete task;
        return promise;
    }
    return promise;
}

// 异步: 返回 Promise<string>
napi_value CoreSelfTest(napi_env env, napi_callback_info /*info*/)
{
    return StartProbeAsync(env, 0, "");
}

// args: host — 异步: 返回 Promise<string>
napi_value CoreNetCheck(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1) {
        return ResolvedPromise(env, "ERR 需要 (host)");
    }
    std::string host = ArgString(env, argv[0]);
    if (host.empty()) {
        return ResolvedPromise(env, "ERR host 为空");
    }
    return StartProbeAsync(env, 1, host);
}

// args: controlURL, authKey, hostname, stateDir, exitNode(空串表示不用出口节点)
napi_value CoreControlUp(napi_env env, napi_callback_info info)
{
    size_t argc = 5;
    napi_value argv[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        GP_LOGE("Go 核心加载失败: %{public}s", err.c_str());
        return MakeString(env, "ERR " + err);
    }
    if (g_coreControlUp == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshControlUp(需重新编译)");
    }
    if (argc < 5) {
        return MakeString(env, "ERR 需要 (controlURL, authKey, hostname, stateDir, exitNode)");
    }
    std::string controlURL = ArgString(env, argv[0]);
    std::string authKey = ArgString(env, argv[1]);
    std::string hostname = ArgString(env, argv[2]);
    std::string stateDir = ArgString(env, argv[3]);
    std::string exitNode = ArgString(env, argv[4]);
    std::string rc = TakeCoreString(g_coreControlUp(
        const_cast<char*>(controlURL.c_str()), const_cast<char*>(authKey.c_str()),
        const_cast<char*>(hostname.c_str()), const_cast<char*>(stateDir.c_str()),
        const_cast<char*>(exitNode.c_str())));
    GP_LOGI("CoreControlUp control=%{public}s host=%{public}s exit=%{public}s rc=%{public}s",
            controlURL.c_str(), hostname.c_str(),
            (exitNode.empty() ? "(none)" : exitNode.c_str()), rc.c_str());
    return MakeString(env, rc);
}

// args: controlURL, authKey, hostname, stateDir, exitNode, fd, mtu
napi_value CoreControlUpWithTun(napi_env env, napi_callback_info info)
{
    size_t argc = 7;
    napi_value argv[7] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        GP_LOGE("Go 核心加载失败: %{public}s", err.c_str());
        return MakeString(env, "ERR " + err);
    }
    if (g_coreControlUpWithTun == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshControlUpWithTun(需重新编译)");
    }
    if (argc < 7) {
        return MakeString(env, "ERR 需要 (controlURL, authKey, hostname, stateDir, exitNode, fd, mtu)");
    }
    std::string controlURL = ArgString(env, argv[0]);
    std::string authKey = ArgString(env, argv[1]);
    std::string hostname = ArgString(env, argv[2]);
    std::string stateDir = ArgString(env, argv[3]);
    std::string exitNode = ArgString(env, argv[4]);
    int32_t fd = ArgInt(env, argv[5]);
    int32_t mtu = ArgInt(env, argv[6]);
    std::string rc = TakeCoreString(g_coreControlUpWithTun(
        const_cast<char*>(controlURL.c_str()), const_cast<char*>(authKey.c_str()),
        const_cast<char*>(hostname.c_str()), const_cast<char*>(stateDir.c_str()),
        const_cast<char*>(exitNode.c_str()), fd, mtu));
    GP_LOGI("CoreControlUpWithTun control=%{public}s host=%{public}s exit=%{public}s "
            "fd=%{public}d mtu=%{public}d rc=%{public}s",
            controlURL.c_str(), hostname.c_str(), (exitNode.empty() ? "(none)" : exitNode.c_str()),
            fd, mtu, rc.c_str());
    return MakeString(env, rc);
}

// 异步: 返回 Promise<string>
napi_value CoreIfProbe(napi_env env, napi_callback_info /*info*/)
{
    return StartProbeAsync(env, 2, "");
}

napi_value CoreControlStatus(napi_env env, napi_callback_info info)
{
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        return MakeString(env, "ERR " + err);
    }
    if (g_coreControlStatus == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshControlStatus(需重新编译)");
    }
    return MakeString(env, TakeCoreString(g_coreControlStatus()));
}

// args: type ("TSMP" / "ICMP" / "disco", 空串按 TSMP)
// 立即返回, 结果通过 CoreControlStatus 的 pings / pingBusy 字段读。
napi_value CorePingPeers(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        return MakeString(env, "ERR " + err);
    }
    if (g_corePingPeers == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshPingPeers(需重新编译)");
    }
    std::string type = (argc >= 1) ? ArgString(env, argv[0]) : std::string("TSMP");
    std::string rc = TakeCoreString(g_corePingPeers(const_cast<char*>(type.c_str())));
    GP_LOGI("CorePingPeers type=%{public}s rc=%{public}s", type.c_str(), rc.c_str());
    return MakeString(env, rc);
}

// (name, timeoutMs) 同步执行 MagicDNS 查询；隧道 state=="up" 后调用，timeoutMs <= 0 按 3000 毫秒。
napi_value CoreDnsProbe(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        return MakeString(env, "ERR " + err);
    }
    if (g_coreDnsProbe == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshDnsProbe(需重新编译)");
    }
    std::string name = (argc >= 1) ? ArgString(env, argv[0]) : std::string("");
    int32_t timeoutMs = (argc >= 2) ? ArgInt(env, argv[1]) : 3000;
    std::string rc = TakeCoreString(g_coreDnsProbe(const_cast<char*>(name.c_str()), timeoutMs));
    GP_LOGI("CoreDnsProbe name=%{public}s rc=%{public}s",
            (name.empty() ? "(auto)" : name.c_str()), rc.c_str());
    return MakeString(env, rc);
}

napi_value CoreControlDown(napi_env env, napi_callback_info info)
{
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        return MakeString(env, "ERR " + err);
    }
    if (g_coreControlDown != nullptr) {
        g_coreControlDown();
    }
    GP_LOGI("CoreControlDown 已调用");
    return MakeString(env, "ok");
}

// (fd, mtu) 挂接预建 VPN TUN；空串表示后台重建已受理，"ERR ..." 表示失败。
napi_value CoreAttachTun(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::string err = EnsureCoreLoaded();
    if (!err.empty()) {
        return MakeString(env, "ERR " + err);
    }
    if (g_coreAttachTun == nullptr) {
        return MakeString(env, "ERR 该核心未导出 ArkMeshAttachTun(需重新编译)");
    }
    if (argc < 1) {
        return MakeString(env, "ERR 需要 (fd, mtu)");
    }
    int32_t fd = ArgInt(env, argv[0]);
    int32_t mtu = (argc >= 2) ? ArgInt(env, argv[1]) : 1420;
    std::string rc = TakeCoreString(g_coreAttachTun(fd, mtu));
    GP_LOGI("CoreAttachTun fd=%{public}d mtu=%{public}d rc=%{public}s",
            fd, mtu, rc.c_str());
    return MakeString(env, rc);
}

} // namespace gobridge
