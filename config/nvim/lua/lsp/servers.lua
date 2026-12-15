--- I use lspconfig, so these are just the overrides

--- Build a `cmd` for tools we launch via `uvx`. Always online -- if you're
--- working offline and have the tool cached, hand-patch this to add
--- `--offline` for the session.
---@param tool string  Tool name as known to uv (e.g. "ruff", "ty")
---@param ... string   Extra args appended after the tool name (e.g. "server")
---@return string[]
local function uvx_cmd(tool, ...)
  local cmd = { "uvx", tool }
  vim.list_extend(cmd, { ... })
  return cmd
end

---@type table<string, vim.lsp.Config>
local M = {
  bashls = {},
  clangd = {},
  gopls = {},
  lua_ls = {
    settings = {
      Lua = {
        completion = {
          callSnippet = "Replace",
        },
        codeLens = {
          enable = true,
        },
        hint = {
          enable = true,
          setType = false,
          paramType = true,
          paramName = "All",
          semicolon = "All",
          arrayIndex = "SameLine",
        },
        diagnostics = {
          globals = {
            "s", "c", "t", "sn", "i", "fmt", "k", "rep", "ai",
          },
        },
      },
    },
  },
  nixd = {
    settings = {
      nixd = {
        formatting = { command = { "nixfmt" } },
      },
    },
    --- When the root is a flake, point nixd at its own nixpkgs and at the
    --- options of its first NixOS / home-manager configuration, so option
    --- completion and hover work in module files.
    before_init = function(_, config)
      local root = config.root_dir
      if not root or vim.fn.filereadable(root .. "/flake.nix") == 0 then
        return
      end
      local flake = ("(builtins.getFlake %q)"):format(root)
      local first = function(attr)
        return ("(builtins.head (builtins.attrValues %s.%s)).options"):format(flake, attr)
      end
      config.settings = vim.tbl_deep_extend("force", config.settings or {}, {
        nixd = {
          nixpkgs = { expr = ("import %s.inputs.nixpkgs { }"):format(flake) },
          options = {
            nixos = { expr = first("nixosConfigurations") },
            ["home-manager"] = { expr = first("homeConfigurations") },
          },
        },
      })
    end,
  },
  ruff = {
    cmd = uvx_cmd("ruff", "server"),
    filetypes = { "python" },
    root_markers = { "pyproject.toml", "ruff.toml", ".ruff.toml", ".git" },
  },
  tombi = { cmd = uvx_cmd("tombi", "lsp") },
  ty = {
    cmd = uvx_cmd("ty", "server"),
    filetypes = { "python" },
    root_markers = { ".git", "pyproject.toml", "ty.toml" },
    settings = {
      ty = {
        diagnosticMode = "workspace",
        completions = {
          autoImport = true,
        },
      },
    },
    single_file_support = true,
  },
}

return M
