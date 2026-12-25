const cli = require("@batteries/cli")
const format = require("@self/format")
const fs = require("@std/fs")
const io = require("@std/io")
const luteIo = require("@lute/io")
const path = require("@std/path")
const process = require("@std/process")

const configs = require("./lib/configs")
const files = require("./lib/files")

const DESCRIPTION = [[

Format Luau source files. Experimental: formatting is still under development, and its output will change.
]]

const function getPositiveInteger(args: cli.Parser, name: string): number?
	const raw = args:get(name)
	if raw == nil then
		return nil
	end
	const value = tonumber(raw)
	if value == nil or value < 1 or value ~= math.floor(value) then
		print(`Error: --{name} must be a positive integer, got '{raw}'.`)
		process.exit(1)
	end
	return value
end

-- `lute.format` settings in `.config.luau`, with the values each accepts.
const SETTINGS: { [string]: { string } | "positive integer" | "boolean" } = {
	columnWidth = "positive integer",
	indentWidth = "positive integer",
	indentType = { "Tabs", "Spaces" },
	lineEndings = { "Unix", "Windows" },
	quoteStyle = { "AutoPreferDouble", "AutoPreferSingle", "ForceDouble", "ForceSingle" },
	callParentheses = { "Always", "NoSingleString", "NoSingleTable", "None", "Input" },
	collapseSimpleStatement = { "Never", "FunctionOnly", "ConditionalOnly", "Always" },
	sortRequires = "boolean",
}

const function isValid(value: unknown, accepted: { string } | "positive integer" | "boolean"): boolean
	if accepted == "boolean" then
		return typeof(value) == "boolean"
	elseif accepted == "positive integer" then
		return typeof(value) == "number" and value >= 1 and value == math.floor(value)
	end
	return typeof(value) == "string" and table.find(accepted, value) ~= nil
end

-- Formatting options from the nearest `.config.luau` files' `lute.format`.
const function configuredOptions(): { [string]: any }
	const options = {}
	for key, setting in configs.findCommandSettings("format") do
		if key == "ignores" then
			continue
		end
		const accepted = SETTINGS[key]
		if accepted == nil then
			io.ewrite(`Warning: {setting.source}: unknown setting lute.format.{key}, ignoring it\n`)
			continue
		elseif not isValid(setting.value, accepted) then
			const expected = if typeof(accepted) == "table"
				then `one of {table.concat(accepted, ", ")}`
				else `a {accepted}`
			error(`{setting.source}: lute.format.{key} must be {expected}`, 0)
		end
		options[key] = setting.value
	end
	return options
end

-- `io.read` returns one chunk per call and errors at the end of the stream; any other error must not pass for the
-- end, or the caller would get truncated source back.
const function readStdin(): string
	const chunks = {}
	while true do
		const ok, chunk = pcall(luteIo.read)
		if ok then
			table.insert(chunks, chunk)
		elseif chunk == "end of file" then
			return table.concat(chunks)
		else
			error(chunk, 0)
		end
	end
end

const function main(...: string)
	const args = cli.parser()
	args:add("help", "flag", { help = "Show this help message", aliases = { "h" } })
	args:add("verbose", "flag", { help = "Enable verbose output", aliases = { "v" } })
	args:add("check", "flag", { help = "Check formatting; exit 1 if any file is unformatted", aliases = { "c" } })
	args:add("no-ignore", "flag", { help = "Format every input, even ones matching lute.format.ignores" })
	args:add("width", "option", { help = "Layout column width (default: 120, or lute.format.columnWidth)" })
	args:add("indent-width", "option", { help = "Columns per indent level (default: 4, or lute.format.indentWidth)" })
	args:add("use-spaces", "flag", { help = "Indent with spaces instead of tabs (or lute.format.indentType)" })
	args:add("stdin", "flag", { help = "Format source read from stdin instead of files, writing the result to stdout" })
	args:add("files", "variadic", { help = "Files or directories to format (defaults to current directory)" })
	args:parse({ ... })

	if args:has("help") then
		print(args:usage("lute format"))
		print(DESCRIPTION)
		print(args:help())
		return
	end

	const check = args:has("check")
	const verbose = args:has("verbose")
	const ok, configured = pcall(configuredOptions)
	if not ok then
		print(`Error: {configured}`)
		process.exit(1)
	end
	-- Flags override the config.
	configured.columnWidth = getPositiveInteger(args, "width") or configured.columnWidth
	configured.indentWidth = getPositiveInteger(args, "indent-width") or configured.indentWidth
	if args:has("use-spaces") then
		configured.indentType = "Spaces"
	end
	const options: format.Options = table.freeze(configured)

	local inputPaths = args:variadics()

	if args:has("stdin") then
		if #inputPaths > 0 then
			io.ewrite("Error: --stdin can't be combined with files.\n")
			process.exit(1)
		end
		const readOk, source = pcall(readStdin)
		if not readOk then
			io.ewrite(`Error: failed to read stdin: {source}\n`)
			process.exit(1)
		end
		const formattedOk, formatted = pcall(format.formatSource, source, options)
		if not formattedOk then
			io.ewrite(`Error: {formatted}\n`)
			process.exit(1)
		end
		if not check then
			io.write(formatted)
		elseif formatted ~= source then
			process.exit(1)
		end
		return
	end

	if #inputPaths == 0 then
		inputPaths = table.freeze({ "." })
	end

	const failed: { string } = {}
	const needsFormatting: { string } = {}

	local sourceFiles = files.getSourceFiles(inputPaths, verbose)
	if not args:has("no-ignore") then
		const ignores = configs.findConfiguredIgnores("format")
		sourceFiles = files.filterIgnored(sourceFiles, ignores, verbose)
	end
	if verbose then
		print(`Found {#sourceFiles} file(s) to format.`)
	end

	for _, sourcePath in sourceFiles do
		const target = path.format(sourcePath)

		if verbose then
			print(`Trying to format {target}`)
		end

		const read, source = pcall(fs.readFileToString, sourcePath)
		if not read then
			if verbose then
				print(`Failed to read {target}`)
			end
			table.insert(failed, `{target}: {source}`)
			continue
		end

		const ok, formatted = pcall(format.formatSource, source, options)
		if not ok then
			if verbose then
				print(`Failed to format {target}`)
			end
			table.insert(failed, `{target}: {formatted}`)
			continue
		end

		if formatted ~= source then
			table.insert(needsFormatting, target)
			if not check then
				fs.writeStringToFile(sourcePath, formatted)
				if verbose then
					print(`Formatted {target}`)
				end
			end
		end
	end

	if verbose then
		if check then
			print(`Checked {#sourceFiles} file(s).`)
			if #needsFormatting == 0 then
				print(`All {#sourceFiles} file(s) were formatted properly.`)
			else
				print(`{#needsFormatting} file(s) were not formatted properly.`)
			end
		else
			print(`Formatted {#needsFormatting} of {#sourceFiles} file(s).`)
		end
	end

	if check and #needsFormatting > 0 then
		print(`\n{#needsFormatting} file(s) not formatted:\n\t- {table.concat(needsFormatting, "\n\t- ")}`)
	end

	if #failed > 0 then
		print(`\n{#failed} file(s) could not be formatted:\n\t- {table.concat(failed, "\n\t- ")}`)
	end

	if #failed > 0 or (check and #needsFormatting > 0) then
		process.exit(1)
	end
end

main(...)
