-- lute-lint-global-ignore(unused_variable)

local config = {}

--- `luau` of a `.config.luau`: the same settings as a `.luaurc`.
export type LuauSettings = {
	read languagemode: ("strict" | "nonstrict" | "nocheck")?,
	read lint: { [string]: boolean }?, -- lint name (or "*") -> enabled
	read linterrors: boolean?,
	read typeerrors: boolean?,
	read globals: { string }?,
	read aliases: { [string]: string }?,
}

export type LintSeverity = "error" | "warning" | "info" | "hint"

--- Settings of one rule in `lute.lint.ruleconfigs`.
export type LintRuleConfig = {
	read ignores: { string }?, -- globs of paths exempt from the rule
	read severity: LintSeverity?,
	read off: boolean?, -- false re-enables a rule an earlier config turned off
	read options: { [string]: unknown }?, -- passed to the rule as `context.options`
	read suppressible: boolean?, -- false makes suppression comments not apply to the rule
}

--- `lute.lint` of a `.config.luau`. Rule implementations and configs given as tables need `require`, which a
--- `.config.luau` can't use, so `extends` names configs by path here.
export type LintConfig = {
	read name: string?, -- identifies this config in errors
	read extends: { string }?, -- require-style paths of configs applied before this one, in order
	read ignores: { string }?, -- globs of paths lute lint skips
	read globals: { [string]: unknown }?, -- passed to every rule as `context.globals`
	read rulepaths: { string }?, -- paths to load local rules from
	read ruleconfigs: { [string]: LintRuleConfig }?,
	read overrides: { LintOverride }?,
}

--- Settings that apply only to the files matching `paths`.
export type LintOverride = LintConfig & {
	read paths: { string },
}

--- `lute.format` of a `.config.luau`: formatting settings, named as in StyLua.
export type FormatConfig = {
	read ignores: { string }?, -- globs of paths lute format skips
	read columnWidth: number?,
	read indentWidth: number?,
	read indentType: ("Tabs" | "Spaces")?,
	read lineEndings: ("Unix" | "Windows")?,
	read quoteStyle: ("AutoPreferDouble" | "AutoPreferSingle" | "ForceDouble" | "ForceSingle")?,
	read callParentheses: ("Always" | "NoSingleString" | "NoSingleTable" | "None" | "Input")?,
	read collapseSimpleStatement: ("Never" | "FunctionOnly" | "ConditionalOnly" | "Always")?,
	read sortRequires: boolean?,
}

--- `lute.check` of a `.config.luau`.
export type CheckConfig = {
	read definitions: { [string]: string }?, -- name -> path of a definition file, relative to the config
}

--- `lute` of a `.config.luau`: settings of lute's commands.
export type LuteConfig = {
	read lint: LintConfig?,
	read format: FormatConfig?,
	read check: CheckConfig?,
}

--- A `.config.luau`, evaluated. Only the sections lute and Luau read are typed; the table holds every other
--- section too, so intersect this type to name a tool's own.
export type Config = {
	read luau: LuauSettings?,
	read lute: LuteConfig?,
}

--- Evaluates the nearest `.config.luau`, looking in `directory` (default: the current directory) and then each
--- parent, and returns it with its path; nothing when no directory up to the root has one. The file runs sandboxed,
--- as Luau runs it: no `require`, and every value must be a string, number, boolean or table.
function config.load(directory: string?): (Config?, string?)
	error("not implemented")
end

return config
