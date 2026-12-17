const luau = require("@std/luau")
const path = require("@std/path")
const process = require("@std/process")

const parseIgnores = require("./parseIgnores")

const configLib = {}

-- Each `.config.luau` from `startDir` up to the root, nearest first, with its path.
function configLib.walkConfigPaths(startDir: string?): () -> (string, { [any]: any })
	local current: string? = startDir or path.format(process.cwd())

	return function(): (string, { [any]: any })
		if current == nil then
			return nil :: any, nil :: any
		end
		const config, configPath = luau.loadConfig(current)
		if config == nil or configPath == nil then
			current = nil
			return nil :: any, nil :: any
		end

		const dir = path.dirname(configPath)
		const parent = path.dirname(dir)
		current = if path.format(parent) == path.format(dir) then nil else path.format(parent)
		return path.format(configPath), config :: any
	end
end

-- Reads `lute.<command>.ignores` from the nearest config that sets it.
function configLib.findConfiguredIgnores(command: string, startDir: string?): parseIgnores.GitignoreData?
	for configPath, config in configLib.walkConfigPaths(startDir) do
		const luteConfig = config.lute
		if luteConfig == nil then
			continue
		elseif typeof(luteConfig) ~= "table" then
			error(`{configPath}: lute must be a table`, 0)
		end

		const commandConfig = luteConfig[command]
		if commandConfig == nil then
			continue
		elseif typeof(commandConfig) ~= "table" then
			error(`{configPath}: lute.{command} must be a table`, 0)
		end

		const ignores = commandConfig.ignores
		if ignores == nil then
			continue
		elseif typeof(ignores) ~= "table" then
			error(`{configPath}: lute.{command}.ignores must be an array of filepaths`, 0)
		end

		for index, ignore in ignores do
			if typeof(index) ~= "number" then
				error(`{configPath}: lute.{command}.ignores must be an array`, 0)
			elseif typeof(ignore) ~= "string" then
				error(`{configPath}: lute.{command}.ignores[{index}] must be a string`, 0)
			end
		end

		return parseIgnores.parseIgnoreContents(path.dirname(configPath), ignores)
	end

	return nil
end

-- Reads `lute.<command>`, each key from the nearest config that sets it, with
-- the path of the config it came from.
function configLib.findCommandSettings(
	command: string,
	startDir: string?
): { [string]: { value: unknown, source: string } }
	const settings = {}
	for configPath, config in configLib.walkConfigPaths(startDir) do
		const luteConfig = config.lute
		if luteConfig == nil then
			continue
		elseif typeof(luteConfig) ~= "table" then
			error(`{configPath}: lute must be a table`, 0)
		end

		const commandConfig = luteConfig[command]
		if commandConfig == nil then
			continue
		elseif typeof(commandConfig) ~= "table" then
			error(`{configPath}: lute.{command} must be a table`, 0)
		end

		for key, value in commandConfig do
			if typeof(key) ~= "string" then
				error(`{configPath}: lute.{command} keys must be strings`, 0)
			end
			if settings[key] == nil then
				settings[key] = { value = value, source = configPath }
			end
		end
	end
	return settings
end

return table.freeze(configLib)
