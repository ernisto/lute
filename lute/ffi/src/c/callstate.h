#pragma once

#include "lua.h"

#include <functional>
#include <vector>

class CallState
{
public:
    ~CallState()
    {
        for (const auto& callback : callbacks)
        {
            callback();
        }
    }

    template<typename T, typename... Args>
    T* create(Args&&... args)
    {
        T* ptr = new T(std::forward<Args>(args)...);

        callbacks.push_back(
            [ptr]()
            {
                delete ptr;
            }
        );

        return ptr;
    }

    /// Registry ref to the first error raised by a Luau callback during the call, or LUA_NOREF.
    int callbackErrorRef = LUA_NOREF;

    /// Whether values may borrow memory that is freed when the call ends, such as copied strings and callbacks.
    bool temporariesAllowed = true;

private:
    std::vector<std::function<void()>> callbacks;
};
