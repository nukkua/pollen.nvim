# pollen.nvim

A REST client for Neovim that lives in `.http` files. It runs requests with `curl`, never blocks the
editor, and shows the response in a split with JSON folding, `jq` filtering and a request history.
The file format follows the JetBrains / VS Code `.http` conventions.

```http
@host = https://httpbin.org

### Login
# @name login
POST {{host}}/post
Content-Type: application/json

{ "user": "me" }

### Use the response of the request above
GET {{host}}/bearer
Authorization: Bearer {{login.response.body.$.json.user}}
```

Put the cursor in a request and press `<CR>` (or run `:Pollen send`).

## Requirements

- Neovim 0.12+
- `curl` 7.70+
- optional: `jq` (the `F` filter and `# @jq`), `node` (JavaScript scripts),
  `openssl` (JWT client assertions), `cargo` (Rust: a faster `T` view on big
  responses, compiled in the background on first use; Lua does it otherwise)

## Install

```lua
-- vim.pack
vim.pack.add({ "https://github.com/nukkua/pollen.nvim" })

-- lazy.nvim
{ "nukkua/pollen.nvim", ft = "http", cmd = "Pollen", opts = {} }
```

## Setup

`setup()` is optional. It records options without loading the client until first use. Options are
merged shallowly. Defaults:

```lua
require("pollen").setup({
  data_dir = vim.fn.stdpath("data") .. "/pollen", -- cookies.txt, globals.json, origins.json
  split = "botright vsplit",                      -- how the response window opens
  fold_above = 200,                               -- non-JSON responses longer than this start folded
  send_on_enter = true,                           -- <CR> sends the request in http buffers
  filetypes = { "http" },                         -- where send_on_enter applies
})
```

Pollen sets no global keymaps. Suggested ones:

```lua
local p = function(sub) return "<cmd>Pollen " .. sub .. "<cr>" end
vim.keymap.set({ "n", "v" }, "<leader>ks", function() require("pollen").run() end, { desc = "Send request" })
vim.keymap.set("n", "<leader>ka", p("all"), { desc = "Send all requests" })
vim.keymap.set("n", "<leader>kr", p("replay"), { desc = "Replay last request" })
vim.keymap.set("n", "<leader>ke", p("env"), { desc = "Select http env" })
vim.keymap.set("n", "<leader>kb", p("scratch"), { desc = "HTTP scratchpad" })
vim.keymap.set("n", "<leader>ku", p("auth"), { desc = "Manage auth" })
```

## Commands

| Command | Does |
| --- | --- |
| `:Pollen send` (or `:Pollen`) | send the request under the cursor; with a range, every request it touches |
| `:Pollen all` | send every request in the file, in order; it stops at the first failure |
| `:Pollen replay` | send the last thing again |
| `:Pollen env [name]` | pick (or set) the active environment |
| `:Pollen types [name]` | show the types view of the JSON response and copy it to the clipboard; `name` renames the root interface (`Root`) |
| `:Pollen scratch` | open a scratch `.http` buffer |
| `:Pollen auth` | OAuth2 config and token manager, plus script globals |
| `:Pollen clear` | forget script globals |

## The response window

`B` body · `H` headers · `A` all · `V` verbose curl output · `S` timing stats · `O` script output ·
`T` TypeScript types · `Y` copy the whole view to the clipboard · `F` jq filter · `[` `]` history · `X` clear history · `<CR>` jump to the request · `<C-c>` cancel ·
`q` close · `?` help. JSON opens folded to its top-level keys.

`T` shows the response as TypeScript interfaces, in the same window. Yank them like any text: `yip` takes the
interface under the cursor, `Y` copies them all to the clipboard, `:w src/gif.ts` saves them.
`:Pollen types Gif` names the root interface.
With a jq filter active, the filtered JSON is used. Types are inferred from this one response:
a key is optional only if some objects of the same array lack it.

## File format

- Requests are separated by `###`. `# comment` and `// comment` lines are ignored.
- `@name = value` defines a variable for the file. `{{name}}` uses it, also in URLs, headers, bodies.
- A URL can continue on following lines that start with `?` or `&`.
- A line before the blank line that starts the body is a header. `Authorization: Basic user:pass` is
  base64-encoded; `Digest`, `NTLM`, `Negotiate` and `AWS key secret region:… service:…` become curl flags.
- `< ./file` in a body includes a file (variables are expanded, except in `multipart`).
- `>> ./out.json` saves the response body; `>>! ` overwrites.
- `HTTP/1.1`, `HTTP/2`, `HTTP/3` after the URL select the protocol.

Variable sources, first match wins: request-script variables, file variables, runtime variables,
script globals, `{{Name.response.body.$.path}}` / `{{Name.response.headers.X}}` /
`{{Name.request.body.$.path}}` of a named request, process environment, then `.env` files and
`http-client.env.json` / `http-client.private.env.json` (nearest directory wins; the active
environment plus `$shared`). Built-ins: `{{$uuid}}`, `{{$timestamp}}`, `{{$date}}`, `{{$randomInt}}`.
Unresolved variables stay as `{{name}}`.

Request metadata comments:

| Comment | Effect |
| --- | --- |
| `# @name x` | name the request (or `### x`) |
| `# @prompt var Text` / `# @secret var Text` | ask for a value first (`@secret` hides input) |
| `# @env-json-key var $.path` | save a JSON field of the response into `var` |
| `# @env-header-key var Header` | save a response header into `var` |
| `# @jq .filter` | filter the shown body |
| `# @delay 500` | wait ms before sending |
| `# @curl-flag value` | pass `--flag value` to curl (`# @curl-insecure`) |

## Scripts

`< {% … %}` runs before the request, `> {% … %}` after it. Either can be a file: `< ./pre.js`,
`> ./check.lua`. JavaScript runs in `node`; a script that starts with `-- lua`, or a `.lua` file, runs in
Neovim. API (a JetBrains/kulala subset): `client.global.set/get/isEmpty/clear/clearAll`, `client.log`,
`client.test`, `client.assert`, `request.variables.set/get`, `request.environment.get`, `response.body`,
`response.headers.valueOf/valuesOf`, `response.status`. A block with only a `< {% %}` script is a
script-only request whose `return` value becomes the response.

**Scripts execute with your privileges, like any code you run. Only send requests from files you trust.**

## OAuth2

Configs live in `http-client.env.json` under `<env>.Security.Auth.<id>` and tokens are saved to
`http-client.private.env.json`. Use `{{$auth.token("id")}}` or `{{$auth.idToken("id")}}`; tokens are
acquired and refreshed automatically. Grant types: Authorization Code (with PKCE), Implicit, Client
Credentials (basic, in body, JWT), Password, Device Authorization. `:Pollen auth` lists, edits,
acquires, refreshes and revokes. **Add `http-client.private.env.json` to your `.gitignore`.**

## Security notes

- Headers and credentials reach curl through a private temp file, not the command line, so they
  don't show up in `ps`. The exception: an HS256 JWT assertion passes the client secret to `openssl`.
- `cookies.txt`, `globals.json` and the private env file are created `0600`.
- OAuth `state`, PKCE verifiers and `{{$uuid}}` come from the OS random source.
- The browser-redirect listener binds to `127.0.0.1` only.

## Health

`:checkhealth pollen`. Help: `:h pollen`.

## License

MIT
