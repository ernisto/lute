const stringext = require("@std/stringext")

const layout = require("./layout")
const lower = require("./lower")

--- Formatting settings, named after StyLua's. Read from `lute.format` in `.config.luau`.
export type Options = {
	--- Column at which lines are broken (default 120).
	read columnWidth: number?,
	--- Indent with tabs or spaces (default "Tabs").
	read indentType: ("Tabs" | "Spaces")?,
	--- Columns per indent level (default 4).
	read indentWidth: number?,
	--- Which quotes strings use (default "AutoPreferDouble").
	read quoteStyle: lower.QuoteStyle?,
	--- When a call with a single string or table argument keeps its parentheses (default "Always").
	read callParentheses: lower.CallParentheses?,
	--- Which blocks holding one simple statement go on one line (default "Never").
	read collapseSimpleStatement: lower.CollapseSimpleStatement?,
	--- Line endings of the output (default "Unix").
	read lineEndings: ("Unix" | "Windows")?,
	--- Sort each run of adjacent `local x = require(...)` by variable name (default false).
	read sortRequires: boolean?,
}

const formatLib = {}

function formatLib.formatSource(source: string, options: Options?): string
	-- Lua reads a CRLF inside a long string as LF too, so this keeps meaning.
	const document = lower.file((string.gsub(source, "\r\n", "\n")), options)
	const rendered = layout.render(document, {
		width = options and options.columnWidth,
		indentWidth = options and options.indentWidth,
		enableTabs = if options and options.indentType then options.indentType == "Tabs" else nil,
	})
	const trimmed = stringext.trim(rendered)
	const result = if trimmed == "" then trimmed else `{trimmed}\n`
	return if options and options.lineEndings == "Windows" then (string.gsub(result, "\n", "\r\n")) else result
end

return table.freeze(formatLib)
