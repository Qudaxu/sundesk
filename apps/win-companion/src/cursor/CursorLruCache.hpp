#pragma once

#include <cstddef>
#include <functional>
#include <list>
#include <optional>
#include <unordered_map>
#include <vector>

namespace sundeck::cursor {

/// Bounded LRU cache with an optional eviction callback (e.g., DestroyIcon).
template <typename Key, typename Value>
class CursorLruCache {
public:
    using EvictFn = std::function<void(const Key&, Value&)>;

    explicit CursorLruCache(std::size_t capacity = 64, EvictFn onEvict = {})
        : capacity_(capacity == 0 ? 1 : capacity), onEvict_(std::move(onEvict)) {}

    ~CursorLruCache() {
        Clear();
    }

    CursorLruCache(const CursorLruCache&) = delete;
    CursorLruCache& operator=(const CursorLruCache&) = delete;

    void Put(const Key& key, Value value) {
        if (auto it = index_.find(key); it != index_.end()) {
            if (onEvict_) onEvict_(it->second->first, it->second->second);
            it->second->second = std::move(value);
            order_.splice(order_.begin(), order_, it->second);
            return;
        }
        while (order_.size() >= capacity_) {
            auto& back = order_.back();
            if (onEvict_) onEvict_(back.first, back.second);
            index_.erase(back.first);
            order_.pop_back();
        }
        order_.emplace_front(key, std::move(value));
        index_[key] = order_.begin();
    }

    Value* Find(const Key& key) {
        auto it = index_.find(key);
        if (it == index_.end()) return nullptr;
        order_.splice(order_.begin(), order_, it->second);
        return &it->second->second;
    }

    [[nodiscard]] bool Contains(const Key& key) const {
        return index_.find(key) != index_.end();
    }

    [[nodiscard]] std::vector<Key> Keys() const {
        std::vector<Key> keys;
        keys.reserve(order_.size());
        for (const auto& entry : order_) {
            keys.push_back(entry.first);
        }
        return keys;
    }

    [[nodiscard]] std::size_t Size() const noexcept { return order_.size(); }

    void Clear() {
        if (onEvict_) {
            for (auto& entry : order_) {
                onEvict_(entry.first, entry.second);
            }
        }
        order_.clear();
        index_.clear();
    }

private:
    std::size_t capacity_;
    EvictFn onEvict_;
    std::list<std::pair<Key, Value>> order_;
    std::unordered_map<Key, typename std::list<std::pair<Key, Value>>::iterator> index_;
};

}  // namespace sundeck::cursor
