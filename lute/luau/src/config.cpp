#include "lute/luau.h"

#include "Luau/Config.h"
#include "Luau/FileUtils.h"
#include "Luau/LuauConfig.h"

#include "lua.h"
#include "lualib.h"

#include <optional>
#include <string>

namespace luauconfig
{

static void pushConfigValue(lua_State* L, const Luau::ConfigValue& value);

static void pushConfigTable(lua_State* L, const Luau::ConfigTable& table)
{
    lua_createtable(L, 0, 0);
    for (const auto& [key, value] : table)
    {
        if (const std::string* name = key.get_if<std::string>())
            lua_pushlstring(L, name->data(), name->size());
        else
            lua_pushnumber(L, *key.get_if<double>());

        pushConfigValue(L, value);
        lua_rawset(L, -3);
    }
}

static void pushConfigValue(lua_State* L, const Luau::ConfigValue& value)
{
    if (const std::string* text = value.get_if<std::string>())
        lua_pushlstring(L, text->data(), text->size());
    else if (const double* number = value.get_if<double>())
        lua_pushnumber(L, *number);
    else if (const bool* boolean = value.get_if<bool>())
        lua_pushboolean(L, *boolean);
    else
        pushConfigTable(L, *value.get_if<Luau::ConfigTable>());
}

static int load(lua_State* L)
{
    std::optional<std::string> dir = lua_isnoneornil(L, 1) ? getCurrentWorkingDirectory() : std::string(luaL_checkstring(L, 1));

    for (; dir; dir = getParentPath(*dir))
    {
        std::string candidate = joinPaths(*dir, Luau::kLuauConfigName);
        if (!isFile(candidate))
            continue;

        std::optional<std::string> source = readFile(candidate);
        if (!source)
            luaL_error(L, "failed to read %s", candidate.c_str());

        std::string error;
        std::optional<Luau::ConfigTable> config = Luau::extractConfig(*source, {}, &error);
        if (!config)
            luaL_error(L, "%s: %s", candidate.c_str(), error.c_str());

        pushConfigTable(L, *config);
        lua_pushlstring(L, candidate.data(), candidate.size());
        return 2;
    }

    return 0;
}

} // namespace luauconfig

LUTE_API int luteopen_luau_config(lua_State* L)
{
    lua_createtable(L, 0, 1);

    lua_pushcfunction(L, luauconfig::load, "load");
    lua_setfield(L, -2, "load");

    lua_setreadonly(L, -1, 1);
    return 1;
}
