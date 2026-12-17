#include "lute/configresolver.h"

#include "Luau/FileUtils.h"
#include "Luau/LinterConfig.h"
#include "Luau/LuauConfig.h"
#include "Luau/StringUtils.h"

#include "lua.h"
#include "lualib.h"

namespace Luau
{

LuteConfigResolver::LuteConfigResolver(Luau::Mode mode)
{
    defaultConfig.mode = mode;
}

const Luau::Config& LuteConfigResolver::getConfig(const Luau::ModuleName& name, const TypeCheckLimits& limits) const
{
    std::optional<std::string> path = getParentPath(name);
    if (!path)
        return defaultConfig;

    return readConfigRec(*path);
}

const Luau::Config& LuteConfigResolver::readConfigRec(const std::string& path) const
{
    auto it = configCache.find(path);
    if (it != configCache.end())
        return it->second;

    std::optional<std::string> parent = getParentPath(path);
    Luau::Config result = parent ? readConfigRec(*parent) : defaultConfig;

    std::optional<std::string> configPath = joinPaths(path, Luau::kConfigName);
    if (!isFile(*configPath))
        configPath = std::nullopt;

    std::optional<std::string> luauConfigPath = joinPaths(path, Luau::kLuauConfigName);
    if (!isFile(*luauConfigPath))
        luauConfigPath = std::nullopt;

    if (configPath && luauConfigPath)
    {
        std::string ambiguousError = format("Both %s and %s files exist", Luau::kConfigName, Luau::kLuauConfigName);
        configErrors.emplace_back(*configPath, std::move(ambiguousError));
    }
    else if (configPath)
    {
        if (std::optional<std::string> contents = readFile(*configPath))
        {
            Luau::ConfigOptions::AliasOptions aliasOpts;
            aliasOpts.configLocation = *configPath;
            aliasOpts.overwriteAliases = true;

            Luau::ConfigOptions opts;
            opts.aliasOptions = std::move(aliasOpts);

            std::optional<std::string> error = Luau::parseConfig(*contents, result, opts);
            if (error)
                configErrors.emplace_back(*configPath, *error);
        }
    }
    else if (luauConfigPath)
    {
        if (std::optional<std::string> contents = readFile(*luauConfigPath))
        {
            Luau::ConfigOptions::AliasOptions aliasOpts;
            aliasOpts.configLocation = *luauConfigPath;
            aliasOpts.overwriteAliases = true;

            std::optional<std::string> error = Luau::extractLuauConfig(*contents, result, aliasOpts, Luau::InterruptCallbacks{});
            if (error)
                configErrors.emplace_back(*luauConfigPath, *error);
        }
    }

    return configCache[path] = result;
}

} // namespace Luau

static const char* modeToString(Luau::Mode mode)
{
    switch (mode)
    {
    case Luau::Mode::NoCheck:
        return "nocheck";
    case Luau::Mode::Strict:
        return "strict";
    case Luau::Mode::Definition:
        return "definition";
    case Luau::Mode::Nonstrict:
        break;
    }
    return "nonstrict";
}

static void pushLintOptions(lua_State* L, const Luau::LintOptions& lintOptions)
{
    lua_createtable(L, 0, 0);
    for (int i = 1; i < static_cast<int>(Luau::LintWarning::Code__Count); i++)
    {
        if (!lintOptions.isEnabled(static_cast<Luau::LintWarning::Code>(i)))
            continue;
        lua_pushboolean(L, 1);
        lua_setfield(L, -2, Luau::kWarningNames[i]);
    }
}

static void pushString(lua_State* L, const std::string& s)
{
    lua_pushlstring(L, s.data(), s.size());
}

// Adapted from luau-lang/lute#908 by tyulpan, on top of LuteConfigResolver.
int resolveConfig_luau(lua_State* L)
{
    std::string filePath = luaL_checkstring(L, 1);

    Luau::LuteConfigResolver resolver(Luau::Mode::Nonstrict);
    std::optional<std::string> parentPath = getParentPath(filePath);
    const Luau::Config& config = parentPath ? resolver.readConfigRec(*parentPath) : resolver.defaultConfig;

    lua_createtable(L, 0, 8);

    lua_pushstring(L, modeToString(config.mode));
    lua_setfield(L, -2, "languageMode");

    lua_createtable(L, 0, 0);
    for (const auto& [key, alias] : config.aliases)
    {
        if (key.empty())
            continue;
        lua_createtable(L, 0, 2);
        pushString(L, alias.value);
        lua_setfield(L, -2, "value");
        pushString(L, alias.originalCase);
        lua_setfield(L, -2, "originalCase");
        lua_setfield(L, -2, key.c_str());
    }
    lua_setfield(L, -2, "aliases");

    lua_pushboolean(L, config.lintErrors);
    lua_setfield(L, -2, "lintErrors");

    lua_pushboolean(L, config.typeErrors);
    lua_setfield(L, -2, "typeErrors");

    lua_createtable(L, static_cast<int>(config.globals.size()), 0);
    for (size_t i = 0; i < config.globals.size(); i++)
    {
        pushString(L, config.globals[i]);
        lua_rawseti(L, -2, static_cast<int>(i + 1));
    }
    lua_setfield(L, -2, "globals");

    pushLintOptions(L, config.enabledLint);
    lua_setfield(L, -2, "enabledLint");

    pushLintOptions(L, config.fatalLint);
    lua_setfield(L, -2, "fatalLint");

    if (!resolver.configErrors.empty())
    {
        lua_createtable(L, static_cast<int>(resolver.configErrors.size()), 0);
        for (size_t i = 0; i < resolver.configErrors.size(); i++)
        {
            lua_createtable(L, 0, 2);
            pushString(L, resolver.configErrors[i].first);
            lua_setfield(L, -2, "path");
            pushString(L, resolver.configErrors[i].second);
            lua_setfield(L, -2, "message");
            lua_rawseti(L, -2, static_cast<int>(i + 1));
        }
        lua_setfield(L, -2, "configErrors");
    }

    return 1;
}
