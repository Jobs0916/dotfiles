-- Autocmds generales que no pertenecen a un plugin concreto.

-- Resalta el texto copiado
vim.api.nvim_create_autocmd("TextYankPost", {
	desc = "Highlight when yanking (copying) text",
	group = vim.api.nvim_create_augroup("kickstart-highlight-yank", { clear = true }),
	callback = function()
		vim.hl.on_yank()
	end,
})

-- Regenera doc/tags si falta (por ejemplo, tras clonar los dotfiles). El
-- archivo está en .gitignore, así que no se versiona.
local doc_dir = vim.fs.joinpath(vim.fn.stdpath("config"), "doc")
if vim.fn.isdirectory(doc_dir) == 1 and vim.fn.filereadable(doc_dir .. "/tags") == 0 then
	pcall(vim.cmd, "helptags " .. vim.fn.fnameescape(doc_dir))
end
