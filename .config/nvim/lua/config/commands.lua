-- Comandos de usuario propios.

vim.api.nvim_create_user_command("BorrarLineasVacias", function()
	vim.cmd([[%g/^\s*$/d]])
end, { desc = "Elimina líneas en blanco en todo el documento" })

-- Alinea un bloque o una selección en columnas.
-- Uso: :Alinear [separador] [espacios]
--   :Alinear        detecta el separador automáticamente
--   :Alinear =      alinea con "=" y 1 espacio
--   :Alinear : 2    alinea con ":" y 2 espacios
vim.api.nvim_create_user_command("Alinear", function(args)
	require("config.align").command(args)
end, { range = true, nargs = "*", desc = "Alinea líneas en columnas usando un separador" })
