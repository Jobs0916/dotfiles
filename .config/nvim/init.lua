-- Punto de entrada de Neovim.
--
-- Estructura:
--   lua/config/   opciones, keymaps, autocmds, comandos, LSP y Java
--   lua/plugins/  configuración de cada plugin (incluido Tuxedo)
--   snippets/     snippets de LuaSnip (guía en snippets/README.md)
--
-- La configuración de Tuxedo vive en lua/plugins/tuxedo.lua: abre el TUI al
-- detectar todo.txt/done.txt, crea done.txt si falta y archiva las tareas
-- completadas sin borrar las entradas que ya existan en done.txt.

-- Debe ir antes de cualquier mapeo con <leader>
vim.g.mapleader = " "

-- Carga en caché los módulos Lua para acelerar el arranque
vim.loader.enable()

-- 1. Paquetes (gestor nativo de Neovim 0.12+)
require("config.pack")

-- 2. Opciones base (indentación, búsqueda, UI, folds, ...)
require("config.options")

-- 3. Autocmds y comandos propios
require("config.autocmds")
require("config.commands")

-- 4. Configuración de plugins
require("plugins.treesitter")
require("plugins.lualine")
require("plugins.todo-comments")
require("plugins.luasnip")
require("plugins.oil")
require("plugins.blink")
require("plugins.gitsigns")
require("plugins.which-key")
require("plugins.telescope")
require("plugins.conform")
require("config.snippets")
require("plugins.colorscheme")
require("plugins.tuxedo")

-- 4.1 Orgmode: agenda, captura y archivos .org.
--
-- El paquete se declara en lua/config/pack.lua. No necesita otros plugins:
-- el parser de tree-sitter se instala con :Org install_treesitter_grammar.
-- Los atajos globales son <leader>oa (agenda) y <leader>oc (captura).
require("orgmode").setup({
	org_agenda_files = { "~/org/**/*" },
	org_default_notes_file = "~/org/refile.org",
	org_capture_templates = {
		t = { description = "Tarea", template = "* TODO %?\n  %u" },
		n = { description = "Nota", template = "* %?\n  %U" },
	},
})

-- LSP experimental de orgmode: completa tags, palabras clave TODO y enlaces.
vim.lsp.enable("org")

-- 5. LSP (Mason, servidores y diagnósticos)
require("config.lsp")
require("config.java")

-- 6. Keymaps generales al final: los plugins ya están configurados
require("config.keymaps")

-- 7. Neovide: zoom y escala dinámica.
--
-- `vim.g.neovide_scale_factor` multiplica el tamaño de fuente y el factor de
-- escala del sistema. Neovide lo relee en caliente, así que cambiarlo actualiza
-- la interfaz sin reiniciar. El zoom se guarda en stdpath("state") para
-- conservarlo entre sesiones.
--
-- Atajos: Ctrl+= / Ctrl++ acerca, Ctrl+- / Ctrl+_ aleja, Ctrl+0 restablece.
-- También hay comandos :NeovideZoomIn, :NeovideZoomOut, :NeovideZoomReset y
-- :NeovideZoomSet.
--
-- Se configura al arrancar y también en UIEnter: así funciona tanto si Neovide
-- inicia Neovim como si se conecta después con --server.
local neovide_zoom_group = vim.api.nvim_create_augroup("neovide-zoom", { clear = true })
local neovide_zoom_ready = false

local function setup_neovide_zoom()
	if neovide_zoom_ready or not vim.g.neovide then
		return
	end
	neovide_zoom_ready = true

	local scale = {
		step = 0.1,
		min = 0.5,
		max = 3.0,
		default = 1.0,
	}
	local state_file = vim.fs.joinpath(vim.fn.stdpath("state"), "neovide-scale-factor")

	local function clamp(value)
		return math.max(scale.min, math.min(scale.max, value))
	end

	local function read_saved_scale()
		local file = io.open(state_file, "r")
		if not file then
			return nil
		end
		local value = tonumber(file:read("*a"))
		file:close()
		if value then
			return clamp(value)
		end
	end

	local function save_scale(value)
		vim.fn.mkdir(vim.fs.dirname(state_file), "p")
		local file = io.open(state_file, "w")
		if file then
			file:write(("%.3f\n"):format(value))
			file:close()
		end
	end

	local function set_scale(value, silent)
		value = clamp(value)
		vim.g.neovide_scale_factor = value
		save_scale(value)
		if not silent then
			vim.notify(
				("Zoom Neovide: %d%%"):format(math.floor(value * 100 + 0.5)),
				vim.log.levels.INFO
			)
		end
		return value
	end

	local function change_scale(delta)
		local current = tonumber(vim.g.neovide_scale_factor) or scale.default
		return set_scale(current + delta)
	end

	-- Restaura el último zoom guardado; si no existe, usa el valor por defecto.
	local saved = read_saved_scale()
	vim.g.neovide_scale_factor = saved
		or tonumber(vim.g.neovide_scale_factor)
		or scale.default

	local function map_zoom(lhs, delta, desc)
		vim.keymap.set({ "n", "v" }, lhs, function()
			change_scale(delta * vim.v.count1)
		end, { desc = desc, silent = true })
	end

	map_zoom("<C-=>", scale.step, "Neovide: acercar")
	map_zoom("<C-+>", scale.step, "Neovide: acercar")
	map_zoom("<C-->", -scale.step, "Neovide: alejar")
	map_zoom("<C-_>", -scale.step, "Neovide: alejar")

	vim.keymap.set({ "n", "v" }, "<C-0>", function()
		set_scale(scale.default)
	end, { desc = "Neovide: restablecer zoom", silent = true })

	vim.api.nvim_create_user_command("NeovideZoomIn", function(args)
		local steps = tonumber(args.args) or 1
		change_scale(scale.step * steps)
	end, { nargs = "?", desc = "Acerca el zoom de Neovide" })

	vim.api.nvim_create_user_command("NeovideZoomOut", function(args)
		local steps = tonumber(args.args) or 1
		change_scale(-scale.step * steps)
	end, { nargs = "?", desc = "Aleja el zoom de Neovide" })

	vim.api.nvim_create_user_command("NeovideZoomReset", function()
		set_scale(scale.default)
	end, { desc = "Restablece el zoom de Neovide" })

	vim.api.nvim_create_user_command("NeovideZoomSet", function(args)
		local value = tonumber(args.args)
		if not value then
			vim.notify("Uso: :NeovideZoomSet <factor> (ej. 1.25)", vim.log.levels.ERROR)
			return
		end
		set_scale(value)
	end, { nargs = 1, desc = "Fija el zoom de Neovide" })

	-- Guarda también los cambios hechos directamente sobre vim.g.
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = neovide_zoom_group,
		callback = function()
			local value = tonumber(vim.g.neovide_scale_factor)
			if value then
				save_scale(clamp(value))
			end
		end,
	})
end

setup_neovide_zoom()
vim.api.nvim_create_autocmd("UIEnter", {
	group = neovide_zoom_group,
	callback = setup_neovide_zoom,
})

-- 8. Servidor para reutilizar la sesión de Neovide.
--
-- La primera instancia escucha en un socket fijo. Las llamadas siguientes usan
-- ese socket para abrir archivos en la misma sesión. La función `neovide` de
-- ~/.bashrc hace la elección y enfoca la ventana existente.
--
-- Neovim borra el socket al salir. Si una sesión anterior no cerró bien, el
-- socket queda viejo: se comprueba y se borra antes de volver a escuchar.
local neovide_socket = vim.fs.joinpath(
	vim.env.XDG_RUNTIME_DIR or vim.fn.stdpath("run"),
	"neovide.sock"
)

local function neovide_socket_alive(address)
	local ok, chan = pcall(vim.fn.sockconnect, "pipe", address, { rpc = false })
	if not ok then
		return false
	end
	pcall(vim.fn.chanclose, chan)
	return true
end

if vim.g.neovide then
	local started = pcall(vim.fn.serverstart, neovide_socket)
	if not started and not neovide_socket_alive(neovide_socket) then
		pcall(os.remove, neovide_socket)
		pcall(vim.fn.serverstart, neovide_socket)
	end
end
