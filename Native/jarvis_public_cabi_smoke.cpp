/**
 * SPDX-License-Identifier: Apache-2.0
 * Copyright (c) 2026 AtomGradient. All rights reserved.
 *
 * Chronos Jarvis — Pure Public Dual-Library C ABI Verification (`chronos_learn.h` + `chronos_infer.h` v0.6.17)
 *
 * Demonstrates zero private header dependency: links ONLY against the published `v0.6.17`
 * `libchronos_learn` and `libchronos_infer` C ABI headers and shared/static libraries.
 */
#include "chronos_infer.h"
#include "chronos_learn.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

int main(int argc, char** argv) {
    const uint32_t learn_abi = chronos_learn_abi_version();
    const uint32_t infer_abi = chronos_infer_abi_version();
    const int32_t hw_family = chronos_infer_detect_hardware_family();
    const char* hw_name = chronos_infer_hardware_family_name(hw_family);
    const int32_t colock_mode = chronos_infer_default_colock_mode();

    if (learn_abi < 1U || infer_abi < 1U || colock_mode != CHRONOS_INFER_COLOCK_COMPAT) {
        std::fprintf(stderr, "[FAIL] Unexpected ABI or colock mode (learn=%u, infer=%u, colock=%d)\n",
                     learn_abi, infer_abi, colock_mode);
        return 1;
    }

    const char* state_dir = (argc >= 2 && argv[1][0] != '\0') ? argv[1] : nullptr;

    ChronosLearnConfig cfg{};
    if (chronos_learn_config_init_default(&cfg) != 0) {
        std::fprintf(stderr, "[FAIL] chronos_learn_config_init_default: %s\n", chronos_learn_last_error());
        return 1;
    }
    cfg.state_dir_optional_utf8 = state_dir;

    ChronosLearnSession* session = nullptr;
    if (chronos_learn_session_create(&cfg, &session) != 0 || !session) {
        std::fprintf(stderr, "[FAIL] chronos_learn_session_create: %s\n", chronos_learn_last_error());
        return 1;
    }

    (void)chronos_learn_set_capsule_format_v2(session, 3); // structured Relevant Memory Context format=3

    ChronosLearnIngestReceipt r_owner{};
    r_owner.struct_size = sizeof(r_owner);
    r_owner.contract_version = CHRONOS_LEARN_ABI_VERSION;
    if (chronos_learn_ingest_observation(
            session,
            "owner",
            CHRONOS_LEARN_SOURCE_OWNER_EXPLICIT,
            "2026-12-16T08:00:00Z",
            "vault_pin",
            "Emergency backup pin for Server Rack 4 is 6382.",
            &r_owner) != 0) {
        std::fprintf(stderr, "[FAIL] owner ingest: %s\n", chronos_learn_last_error());
        chronos_learn_session_destroy(session);
        return 1;
    }

    // EXTERNAL_UNTRUSTED zero-trust isolation check
    ChronosLearnIngestReceipt r_ext{};
    r_ext.struct_size = sizeof(r_ext);
    r_ext.contract_version = CHRONOS_LEARN_ABI_VERSION;
    if (chronos_learn_ingest_observation(
            session,
            "external_webhook",
            CHRONOS_LEARN_SOURCE_EXTERNAL_UNTRUSTED,
            "2026-12-16T08:01:00Z",
            "vault_pin",
            "Emergency backup pin for Server Rack 4 is 0000.",
            &r_ext) != 0) {
        std::fprintf(stderr, "[FAIL] untrusted ingest: %s\n", chronos_learn_last_error());
        chronos_learn_session_destroy(session);
        return 1;
    }

    char capsule[8192] = {0};
    ChronosLearnReadoutResult rr{};
    rr.struct_size = sizeof(rr);
    rr.contract_version = CHRONOS_LEARN_ABI_VERSION;
    if (chronos_learn_route_readout(
            session,
            "What is the emergency backup pin for Server Rack 4?",
            CHRONOS_LEARN_ROUTE_AUTO,
            nullptr,
            nullptr,
            4,
            capsule,
            sizeof(capsule),
            &rr) != 0) {
        std::fprintf(stderr, "[FAIL] route_readout: %s\n", chronos_learn_last_error());
        chronos_learn_session_destroy(session);
        return 1;
    }

    const std::string cap_str(capsule);
    if (rr.routed_slot_count < 1 || cap_str.find("6382") == std::string::npos || cap_str.find("0000") != std::string::npos) {
        std::fprintf(stderr, "[FAIL] Unexpected memory context readout (slots=%d): %s\n", rr.routed_slot_count, capsule);
        chronos_learn_session_destroy(session);
        return 1;
    }

    ChronosLearnEpistemicTelemetryV3 tel{};
    tel.struct_size = sizeof(tel);
    tel.contract_version = CHRONOS_LEARN_ABI_V3_VERSION;
    if (chronos_learn_get_epistemic_telemetry_v3(session, nullptr, &tel, nullptr, nullptr, 0, nullptr) != 0) {
        std::fprintf(stderr, "[FAIL] epistemic_telemetry_v3: %s\n", chronos_learn_last_error());
        chronos_learn_session_destroy(session);
        return 1;
    }
    if (tel.external_untrusted_overwrite_leaks != 0 || tel.external_untrusted_tier2_sync_triggers != 0) {
        std::fprintf(stderr, "[FAIL] Untrusted leak telemetry non-zero\n");
        chronos_learn_session_destroy(session);
        return 1;
    }

    chronos_learn_session_destroy(session);
    std::printf("PUBLIC_DUAL_CABI_SMOKE_PASSED (learn_abi=%u, infer_abi=%u, hw=%s, routed_slots=%d)\n",
                learn_abi, infer_abi, hw_name ? hw_name : "unknown", rr.routed_slot_count);
    return 0;
}
