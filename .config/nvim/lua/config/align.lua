-- Alineación de bloques en columnas.
--
-- Dado un bloque de líneas con la forma
--
--     clave = valor
--
-- se calcula la parte izquierda más ancha y se rellena el resto con espacios
-- para que el separador (=, :, =>, ...) quede en la misma columna:
--
--     variable               = 123
--     total_numeros_a buscar = 40
--     cantidad_pendiente     = 3
--
-- Uso rápido:
--   <leader>a=   alinea el bloque actual o la selección usando "="
--   <leader>a:   alinea el bloque actual o la selección usando ":"
--   <leader>aa   alinea detectando el separador automáticamente
--   :Alinear [separador] [espacios]   (acepta rango: :'<,'>Alinear =>)
--
-- API:
--   M.align(first, last, opts)  alinea el rango [first, last] (1-based)
--   M.block(lnum)               bloque contiguo de líneas alrededor de lnum
--   M.command(args)             implementación de :Alinear
--
-- opts.sep           separador; si falta se detecta automáticamente
-- opts.padding       espacios entre la parte izquierda más ancha y el separador
-- opts.padding_after espacios entre el separador y la parte derecha

local M = {}

-- Separadores que se prueban en la detección automática. El orden solo se usa
-- para desempatar: primero los más habituales.
local AUTO_SEPARATORS = {
	"=",
	":",
	"=>",
	"->",
	"+=",
	"-=",
	"*=",
	"/=",
	"%=",
	"..=",
	"==",
	"!=",
	">=",
	"<=",
	"|",
}

-- Caracteres que, delante de "=", lo convierten en otro operador (+=, ==, >=,
-- ...). Sirven para no partir una línea como "x += 1" en "x +" y "1".
local COMPOUND_BEFORE = {
	["+"] = true,
	["-"] = true,
	["*"] = true,
	["/"] = true,
	["%"] = true,
	["<"] = true,
	[">"] = true,
	["!"] = true,
	["="] = true,
	["~"] = true,
	["&"] = true,
	["|"] = true,
	["^"] = true,
	["."] = true,
}

-- Comprueba que el separador encontrado es realmente el operador buscado y no
-- parte de otro (por ejemplo, el "=" de "=>", "==" o "!=").
local function is_operator(line, start, stop, sep)
	local before = start > 1 and line:sub(start - 1, start - 1) or ""
	local after = line:sub(stop + 1, stop + 1)

	if sep == "=" then
		return not COMPOUND_BEFORE[before] and after ~= "=" and after ~= ">" and after ~= "~"
	elseif sep == ":" then
		-- Exigir un espacio a algún lado para no confundir "obj:metodo()" con
		-- una pareja clave/valor. Así funcionan "clave : valor" y "clave: valor".
		local spaced = before:match("%s") ~= nil or after:match("%s") ~= nil
		return spaced and before ~= ":" and after ~= ":" and after ~= "/"
	elseif sep == "|" then
		return before ~= "|" and after ~= "|"
	end

	return true
end

-- Busca `sep` fuera de cadenas ('...', "..." y `...`). Devuelve el inicio y el
-- fin de la primera aparición válida, o nil.
local function find_separator(line, sep)
	local i = 1
	local quote = nil

	while i <= #line do
		local char = line:sub(i, i)

		if quote then
			if char == "\\" then
				i = i + 2
			else
				if char == quote then
					quote = nil
				end
				i = i + 1
			end
		elseif char == '"' or char == "'" or char == "`" then
			quote = char
			i = i + 1
		elseif line:sub(i, i + #sep - 1) == sep then
			local stop = i + #sep - 1
			if is_operator(line, i, stop, sep) then
				return i, stop
			end
			i = i + 1
		else
			i = i + 1
		end
	end

	return nil
end

-- Separa una línea en parte izquierda y derecha, recortando los espacios que
-- rodean al separador. Devuelve nil si la línea no contiene el separador.
local function split(line, sep)
	local start, stop = find_separator(line, sep)
	if not start then
		return nil
	end

	local left = line:sub(1, start - 1):gsub("%s+$", "")
	local right = line:sub(stop + 1):gsub("^%s+", "")
	return left, right
end

-- Elige el separador que aparece en más líneas. En caso de empate gana el que
-- esté antes en AUTO_SEPARATORS.
local function detect(lines)
	local best, best_score = "=", 0

	for _, sep in ipairs(AUTO_SEPARATORS) do
		local score = 0
		for _, line in ipairs(lines) do
			if not line:match("^%s*$") and find_separator(line, sep) then
				score = score + 1
			end
		end

		if score > best_score then
			best, best_score = sep, score
		end
	end

	return best, best_score
end

-- Devuelve el primer y último número de línea del bloque contiguo (sin líneas
-- en blanco) que contiene a lnum.
function M.block(lnum)
	local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)

	local function blank(index)
		return lines[index]:match("^%s*$") ~= nil
	end

	if lnum < 1 or lnum > #lines or blank(lnum) then
		return lnum, lnum
	end

	local first, last = lnum, lnum
	while first > 1 and not blank(first - 1) do
		first = first - 1
	end
	while last < #lines and not blank(last + 1) do
		last = last + 1
	end

	return first, last
end

-- Alinea las líneas [first, last] del buffer actual.
function M.align(first, last, opts)
	opts = opts or {}

	local bufnr = vim.api.nvim_get_current_buf()
	local lines = vim.api.nvim_buf_get_lines(bufnr, first - 1, last, false)

	local sep = opts.sep
	if not sep or sep == "" then
		sep, _ = detect(lines)
	end

	local padding = math.max(tonumber(opts.padding) or 1, 0)
	local padding_after = math.max(tonumber(opts.padding_after) or 1, 0)

	-- Primera pasada: separar y calcular la anchura máxima de la izquierda.
	local parsed = {}
	local max_width = 0
	local matches = 0

	for index, line in ipairs(lines) do
		local left, right = split(line, sep)
		if left then
			local width = vim.fn.strdisplaywidth(left)
			max_width = math.max(max_width, width)
			parsed[index] = { left = left, right = right, width = width }
			matches = matches + 1
		end
	end

	if matches == 0 then
		vim.notify(("Alinear: ninguna línea contiene %q"):format(sep), vim.log.levels.WARN)
		return
	end

	-- Segunda pasada: reconstruir solo las líneas que contienen el separador.
	local new_lines = {}
	for index, line in ipairs(lines) do
		local item = parsed[index]
		if item then
			local gap = string.rep(" ", max_width - item.width + padding)
			local after = item.right ~= "" and string.rep(" ", padding_after) or ""
			new_lines[index] = item.left .. gap .. sep .. after .. item.right
		else
			new_lines[index] = line
		end
	end

	vim.api.nvim_buf_set_lines(bufnr, first - 1, last, false, new_lines)
end

-- Implementación del comando :Alinear. Acepta "[separador] [espacios]".
function M.command(args)
	local sep, padding = args.args:match("^(%S+)%s*(%d*)$")

	local first, last
	if args.range == 2 then
		first, last = args.line1, args.line2
	else
		first, last = M.block(args.line1)
	end

	M.align(first, last, {
		sep = sep ~= "" and sep or nil,
		padding = padding ~= "" and tonumber(padding) or nil,
	})
end

return M
