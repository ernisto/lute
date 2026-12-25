const fs = require("@std/fs")
const path = require("@std/path")
const process = require("@std/process")
const system = require("@std/system")
const test = require("@std/test")
const testutil = require("../testutil")

const lutePath = path.format(process.execPath())
const workdir = path.join(system.tmpdir(), "lute_format_test")
const fixtures = path.join(process.cwd(), "tests", "cli", "format", "fixtures")

const function fixture(...: string): path.Path
	return path.join(fixtures, ...)
end

const function readNormalizedFile(file: path.Pathlike): string
	return testutil.normalizeLineEndings(fs.readFileToString(file))
end

const function child(...: string): string
	return path.format(path.join(workdir, ...))
end

const function copyDirectory(source: path.Path, destination: path.Path)
	for _, entry in fs.listDirectory(source) do
		const from = path.join(source, entry.name)
		const to = path.join(destination, entry.name)

		if entry.type == "dir" then
			fs.createDirectory(to)
			copyDirectory(from, to)
		else
			fs.writeStringToFile(to, readNormalizedFile(from))
		end
	end
end

const function copyFixture(name: string)
	copyDirectory(fixture(name), workdir)
end

const FORMATTED = readNormalizedFile(fixture("formatting", "formatted.luau"))
const UNFORMATTED = readNormalizedFile(fixture("formatting", "unformatted.luau"))

const function runLuteFrom(cwd: string, ...: string): process.ProcessResult
	const result = process.run({ lutePath, ... }, { cwd = cwd })
	result.stdout = testutil.normalizeLineEndings(result.stdout)
	result.stderr = testutil.normalizeLineEndings(result.stderr)
	return result
end

const function runLute(...: string): process.ProcessResult
	return runLuteFrom(path.format(workdir), ...)
end

-- `process.run` can't write to stdin, so a shell script pipes `source` from a file.
const function formatStdin(source: string, ...: string): process.ProcessResult
	const lute = `"{lutePath}" {table.concat({ "format", "--stdin", ... }, " ")}`
	fs.writeStringToFile(path.join(workdir, "source.txt"), source)

	const script = path.join(workdir, if system.win32 then "pipe.bat" else "pipe.sh")
	fs.writeStringToFile(script, if system.win32 then `@type source.txt | {lute}` else `cat source.txt | {lute}`)

	const shell = if system.win32 then { "cmd", "/c", ".\\pipe.bat" } else { "sh", "pipe.sh" }
	const result = process.run(shell, { cwd = path.format(workdir) })
	result.stdout = testutil.normalizeLineEndings(result.stdout)
	return result
end

test.suite("LuteFormat", function(suite)
	suite:beforeEach(function()
		if fs.exists(workdir) then
			fs.removeDirectory(workdir, { recursive = true })
		end
		fs.createDirectory(workdir, { makeParents = true })
	end)

	suite:afterEach(function()
		if fs.exists(workdir) then
			fs.removeDirectory(workdir, { recursive = true })
		end
	end)

	suite:case("is listed in the top-level help", function(assert)
		const result = runLute("--help")
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, "format          Format specified Luau files. (experimental)")
		assert.strContains(result.stdout, "Format Options:")
	end)

	suite:case("succeeds without work when a path holds no Luau files", function(assert)
		copyFixture("no-luau-files")

		const result = runLute("format", "--verbose", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, "Found 0 file(s) to format.")
		assert.strContains(result.stdout, "Formatted 0 of 0 file(s).")
	end)

	suite:case("leaves an empty file empty", function(assert)
		copyFixture("empty-file")
		const target = child("empty.luau")

		const result = runLute("format", "--verbose", target)
		assert.eq(result.exitcode, 0)
		assert.eq(fs.readFileToString(target), "")
		assert.strNotContains(result.stdout, `Formatted {target}`)
	end)

	suite:case("discovers Luau files recursively under a directory", function(assert)
		copyFixture("discovery")

		const result = runLute("format", "--verbose", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, `Trying to format {child("top.luau")}`)
		assert.strContains(result.stdout, `Trying to format {child("nested", "deep.luau")}`)
		assert.strNotContains(result.stdout, `Trying to format {child("ignored.txt")}`)
	end)

	suite:case("skips files and directories excluded by .gitignore", function(assert)
		copyFixture("gitignored")

		const result = runLute("format", "--verbose", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, `Trying to format {child("src.luau")}`)
		assert.strNotContains(result.stdout, `Trying to format {child("generated.luau")}`)
		assert.strNotContains(result.stdout, `Trying to format {child("vendor", "dep.luau")}`)
	end)

	suite:case("rewrites a file in place when the formatter changes it", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		const result = runLute("format", "--verbose", target)
		assert.eq(result.exitcode, 0)
		assert.eq(fs.readFileToString(target), FORMATTED)
		assert.strContains(result.stdout, `Formatted {target}`)
		assert.strContains(result.stdout, "Formatted 1 of 1 file(s).")
	end)

	suite:case("leaves a file byte-identical when the formatter reports no change", function(assert)
		copyFixture("formatting")
		const target = child("formatted.luau")

		const result = runLute("format", "--verbose", target)
		assert.eq(result.exitcode, 0)
		assert.eq(fs.readFileToString(target), FORMATTED)
		assert.strNotContains(result.stdout, `Formatted {target}`)
		assert.strContains(result.stdout, "Formatted 0 of 1 file(s).")
	end)

	suite:case("--check exits 1 for an unformatted file without rewriting it", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		const result = runLute("format", "--check", target)
		assert.eq(result.exitcode, 1)
		assert.eq(fs.readFileToString(target), UNFORMATTED)
	end)

	suite:case("skips files matched by lute.format.ignores", function(assert)
		copyFixture("configured-ignores")
		const target = child("unformatted.luau")

		const result = runLute("format", "--verbose", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, `Skipping {target}`)
		assert.strNotContains(result.stdout, `Trying to format {target}`)
		assert.eq(fs.readFileToString(target), UNFORMATTED)
	end)

	suite:case("skips directories matched by lute.format.ignores", function(assert)
		copyFixture("ignored-directory")

		const result = runLute("format", "--verbose", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, `Trying to format {child("top.luau")}`)
		assert.strContains(result.stdout, `Skipping {child("nested", "deep.luau")}`)
		assert.strNotContains(result.stdout, `Trying to format {child("nested", "deep.luau")}`)
	end)

	suite:case("reads lute.format.ignores from a config in an ancestor directory", function(assert)
		copyFixture("ancestor-config")
		const project = child("project")

		const result = runLuteFrom(project, "format", "--verbose", ".")
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, "Formatted 0 of 1 file(s).")
		assert.eq(readNormalizedFile(path.join(project, "unformatted.luau")), UNFORMATTED)
	end)

	suite:case("formats later inputs when an earlier one is ignored", function(assert)
		copyFixture("partially-ignored")
		const ignored = child("ignored-unformatted.luau")
		const included = child("included-unformatted.luau")

		const result = runLute("format", "--verbose", ignored, included)
		assert.eq(result.exitcode, 0)
		assert.eq(fs.readFileToString(ignored), UNFORMATTED)
		assert.eq(fs.readFileToString(included), FORMATTED)
		assert.strContains(result.stdout, "Formatted 1 of 1 file(s).")
	end)

	suite:case("applies lute.format.ignores to explicitly named files", function(assert)
		copyFixture("configured-ignores")
		const target = child("unformatted.luau")

		const result = runLute("format", "--verbose", target)
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stdout, `Skipping {target}`)
		assert.eq(fs.readFileToString(target), UNFORMATTED)
	end)

	suite:case("--check exits 0 when the only unformatted file is ignored", function(assert)
		copyFixture("configured-ignores")

		const result = runLute("format", "--check", path.format(workdir))
		assert.eq(result.exitcode, 0)
	end)

	suite:case("--no-ignore formats a file that lute.format.ignores matches", function(assert)
		copyFixture("configured-ignores")
		const target = child("unformatted.luau")

		const result = runLute("format", "--verbose", "--no-ignore", target)
		assert.eq(result.exitcode, 0)
		assert.strNotContains(result.stdout, `Skipping {target}`)
		assert.eq(fs.readFileToString(target), FORMATTED)
	end)

	suite:case("--no-ignore makes --check exit 1 for an ignored unformatted file", function(assert)
		copyFixture("configured-ignores")
		const target = child("unformatted.luau")

		const result = runLute("format", "--check", "--no-ignore", target)
		assert.eq(result.exitcode, 1)
		assert.eq(fs.readFileToString(target), UNFORMATTED)
	end)

	suite:case("errors when lute.format.ignores is not an array of globs", function(assert)
		copyFixture("invalid-ignores")

		const result = runLute("format", path.format(workdir))
		assert.eq(result.exitcode, 1)
		assert.strContains(result.stderr, "lute.format.ignores must be an array of filepaths")
		assert.eq(fs.readFileToString(child("unformatted.luau")), UNFORMATTED)
	end)

	suite:case("reads lute.format settings, each key from the nearest config setting it", function(assert)
		copyFixture("configured-settings")
		const nested = child("nested")

		const result = runLuteFrom(nested, "format", ".")
		assert.eq(result.exitcode, 0)
		assert.eq(readNormalizedFile(path.join(nested, "input.luau")), "print('a')\ndo\n  print('b')\nend\n")
	end)

	suite:case("flags override lute.format settings", function(assert)
		copyFixture("configured-settings")
		const nested = child("nested")

		const result = runLuteFrom(nested, "format", "--indent-width", "4", ".")
		assert.eq(result.exitcode, 0)
		assert.eq(readNormalizedFile(path.join(nested, "input.luau")), "print('a')\ndo\n    print('b')\nend\n")
	end)

	suite:case("errors on an invalid lute.format setting", function(assert)
		copyFixture("invalid-settings")

		const result = runLute("format", path.format(workdir))
		assert.eq(result.exitcode, 1)
		assert.strContains(result.stdout, "lute.format.quoteStyle must be one of AutoPreferDouble")
		assert.eq(fs.readFileToString(child("unformatted.luau")), UNFORMATTED)
	end)

	suite:case("warns about and ignores an unknown lute.format setting", function(assert)
		copyFixture("unknown-settings")

		const result = runLute("format", path.format(workdir))
		assert.eq(result.exitcode, 0)
		assert.strContains(result.stderr, "unknown setting lute.format.notASetting")
		assert.eq(readNormalizedFile(child("input.luau")), "print('a')\n")
	end)

	suite:case("rejects a --width or --indent-width that is not a positive integer", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		for _, option in { "--width", "--indent-width" } do
			for _, value in { "abc", "0", "-4", "2.5" } do
				const result = runLute("format", option, value, target)
				assert.eq(result.exitcode, 1)
				assert.strContains(result.stdout, `Error: {option} must be a positive integer, got '{value}'.`)
				assert.eq(fs.readFileToString(target), UNFORMATTED)
			end
		end
	end)

	suite:case("accepts a positive integer --width and --indent-width", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		const result = runLute("format", "--width", "80", "--indent-width", "2", "--use-spaces", target)
		assert.eq(result.exitcode, 0)
		assert.eq(fs.readFileToString(target), FORMATTED)
	end)

	suite:case("--stdin writes the formatted source to stdout", function(assert)
		const result = formatStdin(UNFORMATTED)
		assert.eq(result.exitcode, 0)
		assert.eq(result.stdout, FORMATTED)
	end)

	suite:case("--stdin reads lute.format settings, keeping warnings out of stdout", function(assert)
		copyFixture("unknown-settings")

		const result = formatStdin('print("a")\n')
		assert.eq(result.exitcode, 0)
		assert.eq(result.stdout, "print('a')\n")
		assert.strContains(result.stderr, "unknown setting lute.format.notASetting")
	end)

	suite:case("--stdin reads a source larger than one read", function(assert)
		const source = string.rep("print(1)\n", 20000)
		const result = formatStdin(source)
		assert.eq(result.exitcode, 0)
		assert.that(result.stdout == source)
	end)

	suite:case("--stdin with --check only reports through the exit code", function(assert)
		const unformatted = formatStdin(UNFORMATTED, "--check")
		assert.eq(unformatted.exitcode, 1)
		assert.eq(unformatted.stdout, "")

		const formatted = formatStdin(FORMATTED, "--check")
		assert.eq(formatted.exitcode, 0)
		assert.eq(formatted.stdout, "")
	end)

	suite:case("--stdin reports a syntax error on stderr", function(assert)
		const result = formatStdin("local = 1")
		assert.eq(result.exitcode, 1)
		assert.eq(result.stdout, "")
		assert.strContains(result.stderr, "Error: ")
	end)

	suite:case("--stdin can't be combined with files", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		const result = formatStdin("print( 1 )", target)
		assert.eq(result.exitcode, 1)
		assert.strContains(result.stderr, "--stdin can't be combined with files")
		assert.eq(fs.readFileToString(target), UNFORMATTED)
	end)

	suite:case("accepts -c and -v as aliases for --check and --verbose", function(assert)
		copyFixture("formatting")
		const target = child("unformatted.luau")

		const long = runLute("format", "--check", "--verbose", target)
		const short = runLute("format", "-cv", target)
		assert.eq(long.exitcode, 1)
		assert.eq(short.exitcode, long.exitcode)
		assert.eq(short.stdout, long.stdout)
	end)
end)
