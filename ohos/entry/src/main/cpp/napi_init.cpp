#include "napi/native_api.h"
#include "bridge/go_probe.h"
#include "utils/logger.h"
#include <string>

// Module exports
static napi_value ExportModule(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "coreSelfTest", nullptr, gobridge::CoreSelfTest, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreNetCheck", nullptr, gobridge::CoreNetCheck, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreIfProbe", nullptr, gobridge::CoreIfProbe, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreControlUp", nullptr, gobridge::CoreControlUp, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreControlUpWithTun", nullptr, gobridge::CoreControlUpWithTun, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreControlStatus", nullptr, gobridge::CoreControlStatus, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "corePingPeers", nullptr, gobridge::CorePingPeers, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreDnsProbe", nullptr, gobridge::CoreDnsProbe, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreControlDown", nullptr, gobridge::CoreControlDown, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "coreAttachTun", nullptr, gobridge::CoreAttachTun, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    LOGI("NAPI", "ArkMesh NAPI module exported with " + std::to_string(sizeof(desc) / sizeof(desc[0])) + " functions");
    return exports;
}

// Register NAPI module using NAPI_MODULE macro
static napi_module arkMeshModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = ExportModule,
    .nm_modname = "ArkMesh",
    .nm_priv = nullptr,
    .reserved = {nullptr, nullptr, nullptr, nullptr}
};

extern "C" __attribute__((constructor)) void RegisterArkMeshModule() {
    napi_module_register(&arkMeshModule);
}
