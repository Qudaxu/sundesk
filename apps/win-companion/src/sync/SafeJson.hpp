#pragma once

#include <cstdint>
#include <limits>
#include <string>
#include <string_view>

#include <nlohmann/json.hpp>

namespace sundeck::sync {

[[nodiscard]] inline std::string JsonString(
    const nlohmann::json& obj,
    std::string_view key,
    const std::string& fallback = "") {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || !it->is_string()) return fallback;
    return it->get_ref<const std::string&>();
}

[[nodiscard]] inline bool JsonBool(
    const nlohmann::json& obj,
    std::string_view key,
    bool fallback = false) noexcept {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || !it->is_boolean()) return fallback;
    return it->get<bool>();
}

[[nodiscard]] inline std::uint64_t JsonUint64(
    const nlohmann::json& obj,
    std::string_view key,
    std::uint64_t fallback = 0) noexcept {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_boolean() || it->is_number_float()) return fallback;
    if (it->is_number_unsigned()) {
        return it->get<std::uint64_t>();
    }
    if (it->is_number_integer()) {
        const auto signedVal = it->get<std::int64_t>();
        return signedVal >= 0 ? static_cast<std::uint64_t>(signedVal) : fallback;
    }
    return fallback;
}

[[nodiscard]] inline std::int64_t JsonInt64(
    const nlohmann::json& obj,
    std::string_view key,
    std::int64_t fallback = 0) noexcept {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_boolean() || it->is_number_float()) return fallback;
    if (it->is_number_unsigned()) {
        const auto unsignedVal = it->get<std::uint64_t>();
        if (unsignedVal <= static_cast<std::uint64_t>((std::numeric_limits<std::int64_t>::max)())) {
            return static_cast<std::int64_t>(unsignedVal);
        }
        return fallback;
    }
    if (it->is_number_integer()) {
        return it->get<std::int64_t>();
    }
    return fallback;
}

[[nodiscard]] inline int JsonInt(
    const nlohmann::json& obj,
    std::string_view key,
    int fallback = 0) noexcept {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_boolean() || it->is_number_float()) return fallback;
    if (it->is_number_unsigned()) {
        const auto unsignedVal = it->get<std::uint64_t>();
        if (unsignedVal <= static_cast<std::uint64_t>((std::numeric_limits<int>::max)())) {
            return static_cast<int>(unsignedVal);
        }
        return fallback;
    }
    if (it->is_number_integer()) {
        const auto signedVal = it->get<std::int64_t>();
        if (signedVal >= (std::numeric_limits<int>::min)() &&
            signedVal <= (std::numeric_limits<int>::max)()) {
            return static_cast<int>(signedVal);
        }
        return fallback;
    }
    return fallback;
}

[[nodiscard]] inline std::uint16_t JsonUint16(
    const nlohmann::json& obj,
    std::string_view key,
    std::uint16_t fallback = 0) noexcept {
    if (!obj.is_object()) return fallback;
    const auto it = obj.find(key);
    if (it == obj.end() || it->is_boolean() || it->is_number_float()) return fallback;
    if (it->is_number_unsigned()) {
        const auto unsignedVal = it->get<std::uint64_t>();
        if (unsignedVal <= (std::numeric_limits<std::uint16_t>::max)()) {
            return static_cast<std::uint16_t>(unsignedVal);
        }
        return fallback;
    }
    if (it->is_number_integer()) {
        const auto signedVal = it->get<std::int64_t>();
        if (signedVal >= 0 && signedVal <= (std::numeric_limits<std::uint16_t>::max)()) {
            return static_cast<std::uint16_t>(signedVal);
        }
        return fallback;
    }
    return fallback;
}

[[nodiscard]] inline nlohmann::json JsonArray(
    const nlohmann::json& obj,
    std::string_view key) {
    if (!obj.is_object()) return nlohmann::json::array();
    const auto it = obj.find(key);
    if (it == obj.end() || !it->is_array()) return nlohmann::json::array();
    return *it;
}

[[nodiscard]] inline const nlohmann::json* JsonObjectOrNull(
    const nlohmann::json& obj,
    std::string_view key) noexcept {
    if (!obj.is_object()) return nullptr;
    const auto it = obj.find(key);
    if (it == obj.end() || !it->is_object()) return nullptr;
    return &(*it);
}

[[nodiscard]] inline nlohmann::json JsonValueOrNull(
    const nlohmann::json& obj,
    std::string_view key) {
    if (!obj.is_object()) return nlohmann::json(nullptr);
    const auto it = obj.find(key);
    if (it == obj.end()) return nlohmann::json(nullptr);
    return *it;
}

}  // namespace sundeck::sync
