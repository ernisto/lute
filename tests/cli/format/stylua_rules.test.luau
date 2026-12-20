const test = require("@std/test")

const format = require("@commands/format/format")

-- Each expectation is StyLua 2.7's output for the same input and settings.
const function fmt(source: string, options: format.Options?): string
	return format.formatSource(source, options)
end

test.suite("FormatStyluaRules", function(suite)
	suite:case("quoteStyle picks the quote that needs fewer escapes", function(assert)
		assert.eq(fmt("local s = 'a'\n"), 'local s = "a"\n')
		assert.eq(fmt("local s = 'say \"hi\"'\n"), "local s = 'say \"hi\"'\n")
		assert.eq(fmt('local s = "a"\n', { quoteStyle = "AutoPreferSingle" }), "local s = 'a'\n")
		assert.eq(fmt("local s = 'say \"hi\"'\n", { quoteStyle = "ForceDouble" }), 'local s = "say \\"hi\\""\n')
	end)

	suite:case("callParentheses None drops them around a lone string or table", function(assert)
		const options: format.Options = { callParentheses = "None" }
		assert.eq(fmt('require("x")\nf({ a = 1 })\nf("x"):g()\n', options), 'require "x"\nf { a = 1 }\nf("x"):g()\n')
		assert.eq(fmt("f(`x`)\n", options), "f(`x`)\n")
	end)

	suite:case("collapseSimpleStatement ConditionalOnly", function(assert)
		const options: format.Options = { collapseSimpleStatement = "ConditionalOnly" }
		assert.eq(fmt("if x then\n\treturn\nend\n", options), "if x then return end\n")
		assert.eq(fmt("if x then\n\ta += 1\nend\n", options), "if x then\n\ta += 1\nend\n")
		assert.eq(fmt("local function f()\n\treturn 1\nend\n", options), "local function f()\n\treturn 1\nend\n")
	end)

	suite:case("sortRequires sorts runs of adjacent requires by name", function(assert)
		const source =
			"-- header\nlocal b = require(b)\nlocal a = require(a)\n\nlocal d = require(d)\nlocal c = require(c)\nprint(1)\n"
		assert.eq(
			fmt(source, { sortRequires = true }),
			"-- header\nlocal a = require(a)\nlocal b = require(b)\n\nlocal c = require(c)\nlocal d = require(d)\nprint(1)\n"
		)
		assert.eq(fmt(source), source)
	end)

	suite:case("lineEndings Windows writes CRLF", function(assert)
		assert.eq(fmt("local x = 1\nlocal y = 2\n", { lineEndings = "Windows" }), "local x = 1\r\nlocal y = 2\r\n")
	end)

	suite:case("a table stays expanded when written with a newline after the brace", function(assert)
		assert.eq(fmt("local t = {\n\ta = 1 }\n"), "local t = {\n\ta = 1,\n}\n")
		assert.eq(fmt("local t = { a = 1,\n}\n"), "local t = { a = 1 }\n")
	end)

	suite:case("a call chain of three calls with an inner function hangs", function(assert)
		const source = "local a = query.find(c):filter(function(x) return x end):map(function(n) return n end)\n"
		assert.eq(
			fmt(source),
			"local a = query\n\t.find(c)\n\t:filter(function(x)\n\t\treturn x\n\tend)\n\t:map(function(n)\n\t\treturn n\n\tend)\n"
		)
		-- A base no longer than an indent keeps its first call.
		assert.eq(
			fmt((string.gsub(source, "query", "abc"))),
			"local a = abc.find(c)\n\t:filter(function(x)\n\t\treturn x\n\tend)\n\t:map(function(n)\n\t\treturn n\n\tend)\n"
		)
	end)

	suite:case("a long string value hangs after `=`", function(assert)
		const long = string.rep("x", 120)
		assert.eq(fmt(`local s = "{long}"\n`), `local s =\n\t"{long}"\n`)
	end)

	suite:case("arguments expand one per line when the call does not fit", function(assert)
		const source = `call({string.rep("a", 50)}, {string.rep("b", 50)}, {string.rep("c", 50)})\n`
		assert.eq(
			fmt(source),
			`call(\n\t{string.rep("a", 50)},\n\t{string.rep("b", 50)},\n\t{string.rep("c", 50)}\n)\n`
		)
	end)

	suite:case("keeps comments before a closing brace or an argument on their own lines", function(assert)
		const source = "local t = {\n\ta = 1,\n\t-- c\n}\nlocal e = {\n\t-- only\n}\n"
			.. "type T = {\n\ta: number,\n\t-- c\n}\nf(\n\t-- lead\n\tfunction() end\n)\n"
		assert.eq(fmt(source), source)
	end)

	suite:case("honors stylua: ignore", function(assert)
		const source = "-- stylua: ignore\nlocal   x   =   1\nlocal   y=2\n"
		assert.eq(fmt(source), "-- stylua: ignore\nlocal   x   =   1\nlocal y = 2\n")
		-- Kept byte for byte, through quoted singleton types and trailing comments.
		const typed = '-- stylua: ignore\ntype T =\n\t| "A"    -- a\n\t| "Bc"   -- b\n'
		assert.eq(fmt(typed), typed)
	end)
end)
