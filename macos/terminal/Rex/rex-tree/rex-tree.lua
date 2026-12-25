--[[
rex-tree.lua — a floating directory tree for Rex.

Install it in ~/.config/rex/init.lua:

    dofile("/Users/lex/git/knowledge/macos/terminal/Rex/rex-tree/rex-tree.lua")
    rex_tree.setup{}

Then "rex config reload" and press Ctrl+Space in any session.

The tree is a floating layer holding a terminal whose program is "cat". Rex
writes the tree into that terminal, so the tree looks like any other Rex
block, floats over the session, and takes focus while it is open.

Keys live in a Rex *key mode* named "tree" (see the Key Modes page of the
Rex docs). The mode is exclusive, so nothing you type can leak into the
terminal under the tree. Every key in the mode runs a custom action; Rex
does not allow Lua functions to be bound inside a mode.
]]

local M = {}

local TERM   = "com.superlogical.terminal"
local FLAVOR = "com.superlogical.terminal.shell"
local MODE   = "tree"

M.opts = {
  toggle_key  = "ctrl+space",      -- opens and closes the tree
  root        = nil,               -- nil = working directory of the focused block
  open        = { "open" },        -- command that opens the selected file
  x = 0.02, y = 0.06,              -- layer bounds, fractions of the window
  w = 0.34, h = 0.80,
  hidden      = false,              -- show dotfiles
  max_entries = 2000,              -- entries read per directory
  max_depth   = 12,                -- how deep the filter walks
}

local S = {
  layer_id   = nil,
  block_id   = nil,
  session_id = nil,
  prev_block = nil,
  root       = nil,
  expanded   = {},
  mode_active = false,
  rows       = {},
  cursor     = 1,
  scroll     = 0,
  hidden     = false,
  filter     = "",
}

-- Colors -------------------------------------------------------------------

local C = {
  reset = "\27[0m",
  dim   = "\27[2m",
  dir   = "\27[1;34m",
  sym   = "\27[36m",
  sel   = "\27[7m",
  head  = "\27[1m",
  hit   = "\27[1;33m",
}

-- Helpers ------------------------------------------------------------------

local function log(fmt, ...)
  local ok, msg = pcall(string.format, fmt, ...)
  if ok then pcall(rex.log, "[rex-tree] " .. msg) end
end

local function truncate(s, n)
  if n <= 0 then return "" end
  if #s <= n then return s end
  local cut = s:sub(1, n)
  -- do not end in the middle of a UTF-8 sequence
  while #cut > 0 and cut:byte(#cut) >= 0x80 and cut:byte(#cut) < 0xC0 do
    cut = cut:sub(1, #cut - 1)
  end
  return cut
end

local function join_path(dir, name)
  if dir:sub(-1) == "/" then return dir .. name end
  return dir .. "/" .. name
end

local function basename(path)
  local base = path:gsub("/+$", "")
  return base:match("([^/]+)$") or base
end

-- Reading the file system --------------------------------------------------

local function entries_of(path)
  local res, err = rex.block.call(TERM, "list_dir", {
    block_id  = S.block_id,
    path      = path,
    files     = true,
    limit     = M.opts.max_entries,
  })
  if not res then
    log("list_dir failed for %s: %s", tostring(path), tostring(err))
    return {}
  end
  if res.status ~= "ok" then
    log("list_dir status %s for %s", tostring(res.status), tostring(path))
    return {}
  end
  return res.entries or {}
end

-- Collect the visible rows. Without a filter only expanded folders are
-- walked; with a filter everything is walked so that collapsed folders can
-- still match.
local function collect_rows()
  local rows = {}
  local root = S.root
  local filtering = S.filter ~= ""

  local function walk(dir, depth)
    if depth > M.opts.max_depth then return end
    local ents = entries_of(dir)
    table.sort(ents, function(a, b)
      local ad, bd = not a.file, not b.file
      if ad ~= bd then return ad end
      return a.name:lower() < b.name:lower()
    end)
    for _, e in ipairs(ents) do
      if e.name ~= "." and e.name ~= ".." then
        local show = S.hidden or e.name:sub(1, 1) ~= "."
        if show then
          local isdir = not e.file
          local full = join_path(dir, e.name)
          local expanded = isdir and S.expanded[full] or false
          rows[#rows + 1] = {
            name = e.name,
            path = full,
            dir = isdir,
            sym = e.symlink,
            depth = depth,
            expanded = expanded,
          }
          if isdir and (expanded or filtering) then walk(full, depth + 1) end
        end
      end
    end
  end

  rows[1] = {
    name = basename(root),
    path = root,
    dir = true,
    sym = false,
    depth = 0,
    expanded = true,
  }
  walk(root, 1)
  return rows
end

-- Keep the rows that match the filter, plus the ancestors that lead to them.
local function filter_rows(rows)
  local needle = S.filter:lower()
  if needle == "" then return rows end

  local matched = {}
  for i, r in ipairs(rows) do
    if r.name:lower():find(needle, 1, true) then matched[i] = true end
  end

  local out = {}
  local stack = {}
  for i, r in ipairs(rows) do
    while #stack > 0 and stack[#stack].depth >= r.depth do
      table.remove(stack)
    end
    local keep = matched[i]
    if not keep then
      for k = 1, #stack do
        if matched[stack[k].index] then keep = true break end
      end
    end
    if keep then out[#out + 1] = r end
    if r.dir then stack[#stack + 1] = { index = i, depth = r.depth } end
  end
  return out
end

-- Drawing ------------------------------------------------------------------

local function row_line(row, selected, cols, needle)
  local indent = string.rep("  ", row.depth)
  local marker = "  "
  if row.dir then
    marker = row.expanded and "\226\152\190 " or "\226\152\184 "
  end
  local name = row.name
  local color = C.reset
  if row.sym then
    color = C.sym
    name = name .. " \226\134\146"
  elseif row.dir then
    color = C.dir
  end
  local text = indent .. marker .. name
  if needle ~= "" then
    -- highlight the matched part of the name
    local lower = name:lower()
    local at = lower:find(needle, 1, true)
    if at then
      text = indent .. marker .. name:sub(1, at - 1) .. C.hit ..
             name:sub(at, at + #needle - 1) .. color .. name:sub(at + #needle)
    end
  end
  if selected then
    text = C.sel .. color .. text .. C.reset
  else
    text = color .. text .. C.reset
  end
  return truncate(text, cols - 1) .. "\27[K"
end

-- The frame is written to the terminal as if it were typed, so it travels
-- through the line discipline: the program ("cat") reads it back and the
-- terminal interprets it. Keep the frame one line shorter than the screen,
-- otherwise the trailing newline scrolls the tree up by one line.
-- Forward declaration: compose() is defined before write_frame() and calls it.
local write_frame

local function compose()
  local sz = rex.block.call(TERM, "size", { block_id = S.block_id })
  local cols = (sz and sz.columns) or 80
  local lines = (sz and sz.rows) or 24
  if cols < 20 then cols = 20 end
  if lines < 5 then lines = 5 end

  local body = math.max(1, lines - 3)
  local count = #S.rows
  if count == 0 then return end
  if S.cursor > count then S.cursor = count end
  if S.cursor < 1 then S.cursor = 1 end
  if S.scroll > count - body then S.scroll = count - body end
  if S.scroll < 0 then S.scroll = 0 end
  if S.cursor < S.scroll + 1 then S.scroll = S.cursor - 1 end
  if S.cursor > S.scroll + body then S.scroll = S.cursor - body end

  local out = {}
  local header = S.root
  if S.filter ~= "" then
    header = header .. "  \226\128\148 " .. S.filter
  end
  out[#out + 1] = C.head .. truncate(header, cols - 1) .. C.reset .. "\27[K"
  local last = math.min(count, S.scroll + body)
  for i = S.scroll + 1, last do
    out[#out + 1] = row_line(S.rows[i], i == S.cursor, cols, S.filter:lower())
  end
  local hint = "ctrl+space close \226\128\148 type to filter \226\128\148 enter open \226\128\148 space fold"
  out[#out + 1] = C.dim .. truncate(hint, cols - 1) .. C.reset .. "\27[K"

  -- home the cursor and wipe whatever the previous frame left behind
  local text = "\27[H\27[J" .. table.concat(out, "\n") .. "\n"
  write_frame(text)
end

-- The terminal input queue is small, so the frame goes out in chunks.
function write_frame(text)
  local step = 256
  local pos = 1
  while pos <= #text do
    local ok, err = rex.block.call(TERM, "write", {
      block_id = S.block_id,
      data = text:sub(pos, pos + step - 1),
    })
    if not ok then
      log("write failed: %s", tostring(err))
      return
    end
    pos = pos + step
  end
end

local function render()
  if not S.block_id then return end
  S.rows = filter_rows(collect_rows())
  if #S.rows == 0 then return end
  compose()
end

-- Opening and closing ------------------------------------------------------

-- The working directory of a block.
--
-- "pwd" is not a good source here: it answers nil for a shell that has not
-- been polled yet, and when it does answer it returns a file:// URL that can
-- carry a host ("file://Mac-mini.local/Users/lex"). Stripping only the scheme
-- would leave "Mac-mini.local/Users/lex", which is not a path -- list_dir
-- then answers status=missing and the tree comes out empty.
--
-- "list_dir" without a path asks the block itself for its current directory
-- and hands it back as res.path. It follows a "cd" typed in the shell, so
-- the tree can track the terminal. Use "pwd" only as a fallback.
local function cwd_of(block_id)
  if not block_id then return nil end

  local res = rex.block.call(TERM, "list_dir", {
    block_id = block_id,
    files   = false,
    limit   = 1,
  })
  local dir = res and res.path
  if type(dir) == "string" and dir ~= "" then
    dir = dir:gsub("/+$", "")
    if dir ~= "" then return dir end
  end

  local p = rex.block.call(TERM, "pwd", { block_id = block_id })
  dir = p and p.pwd
  if type(dir) == "string" then
    dir = dir:gsub("^file://", "")
    dir = dir:gsub("^[^/]*", "")   -- drop the host, if any
    if dir == "" then dir = "/" end
    dir = dir:gsub("/+$", "")
    if dir ~= "" then return dir end
  end
  return nil
end

-- The block the user is looking at. An action knows its own block in ctx,
-- but a script ("rex do ...") has no such context, so fall back to the
-- focused block of the session.
local function focused_block_id(ctx)
  if ctx and ctx.block_id then return ctx.block_id end
  local view = rex.session.view()
  if not view then return nil end
  -- The active window is the one the user is looking at. Its focused
  -- block is the terminal the tree should follow. Fall back to any
  -- window's focused block only when the active one has none.
  local active = view.active_window_id
  local fallback = nil
  for _, w in ipairs(view.windows or {}) do
    local id = w.focused_block_id
    if id then
      if w.window_id == active then return id end
      if not fallback then fallback = id end
    end
  end
  return fallback
end

-- The terminal echoes what is typed into it until "stty -echo" has run in
-- the program, and the first frame would show up as literal escape codes.
-- Wait for the echo to be off before writing anything.
local function wait_for_echo_off(id)
  for _ = 1, 80 do
    local m = rex.block.call(TERM, "input_mode", { block_id = id })
    if m == nil then return false end
    if m.echo == false then return true end
  end
  return false
end

-- The key mode keeps the keyboard away from the terminal under the
-- tree. It only exists while the tree is open, so remember whether it
-- was entered: asking a client to leave a mode it never entered is an
-- error ("Exit Mode isn't available here right now").
local function enter_mode()
  local ok, err = pcall(rex.client.queue, "client.mode.enter", { name = MODE })
  if ok then
    S.mode_active = true
  else
    log("mode enter failed: %s", tostring(err))
  end
end

local function exit_mode()
  if not S.mode_active then return end
  S.mode_active = false
  local ok, err = pcall(rex.client.queue, "client.mode.exit")
  if not ok then log("mode exit failed: %s", tostring(err)) end
end

-- close_tree and alive are defined below; open_tree needs them, so
-- declare them first.
local close_tree
local alive

local function open_tree(ctx, args)
  args = args or {}
  if S.block_id then
    -- The tree can die with its session (rex kill, session closed). Only
    -- treat it as open when it is really still there; otherwise a stale
    -- block id makes toggle close a tree that is already gone and never
    -- open a new one.
    if alive() then
      close_tree()
      return true
    end
    S.layer_id = nil
    S.block_id = nil
    S.session_id = nil
  end
  local source = focused_block_id(ctx)
  local root = args.root or M.opts.root or cwd_of(source)
  if not root then root = os.getenv("HOME") or "/" end
  root = root:gsub("/+$", "")
  if root == "" then root = "/" end

  local session_id = ctx and ctx.session_id
  local res, err = rex.session.new_layer({
    bounds = { x = M.opts.x, y = M.opts.y, w = M.opts.w, h = M.opts.h },
    layout = rex.layout.block{
      flavor = FLAVOR,
      options = {
        shell = "none",
        login = false,
        command = { "/bin/sh", "-c",
                    "stty -echo -icrnl opost onlcr 2>/dev/null; exec cat" },
        cwd = root,
      },
    },
    focus = true,
    session_id = session_id,
  })
  if not res then
    log("new_layer failed: %s", tostring(err))
    return false
  end
  S.layer_id = res.layer_id
  S.block_id = res.block_ids and res.block_ids[1]
  S.session_id = session_id
  S.prev_block = source
  S.root = root
  S.expanded = { [root] = true }
  S.cursor = 1
  S.scroll = 0
  S.hidden = M.opts.hidden
  S.filter = ""
  S.mode_active = false

  if S.block_id then
    wait_for_echo_off(S.block_id)
    -- wipe anything the program printed while starting up
    pcall(rex.block.call, TERM, "clear", { block_id = S.block_id })
    render()
  end
  enter_mode()
  return true
end

function close_tree()
  if not S.layer_id then return true end
  local layer_id = S.layer_id
  S.layer_id = nil
  S.block_id = nil
  S.filter = ""
  local ok, err = rex.session.close_layer({ layer_id = layer_id, session_id = S.session_id })
  if not ok then log("close_layer failed: %s", tostring(err)) end
  exit_mode()
  return true
end

-- Is the tree still there? It can disappear without us noticing.
alive = function()
  if not S.block_id then return false end
  local ok, sz = pcall(rex.block.call, TERM, "size", { block_id = S.block_id })
  if not ok or not sz then
    S.layer_id = nil
    S.block_id = nil
    return false
  end
  return true
end

-- Tree commands ------------------------------------------------------------

local function current()
  return S.rows and S.rows[S.cursor] or nil
end

local function move(delta)
  if not alive() then return end
  S.cursor = S.cursor + delta
  if S.cursor < 1 then S.cursor = 1 end
  if S.cursor > #S.rows then S.cursor = #S.rows end
  render()
end

local function jump_to(where)
  if not alive() then return end
  if where == "top" then
    S.cursor = 1
  elseif where == "bottom" then
    S.cursor = #S.rows
  elseif where == "parent" then
    local row = current()
    if row and row.depth > 0 then
      local parent = row.path:match("^(.*)/[^/]+/?$")
      for i, r in ipairs(S.rows) do
        if parent and r.path == parent then S.cursor = i break end
      end
    end
  end
  render()
end

local function fold(direction)
  if not alive() then return end
  local row = current()
  if not row then return end
  if direction == "in" then
    if row.dir then S.expanded[row.path] = true end
  else
    if row.dir and row.expanded then
      S.expanded[row.path] = nil
    else
      jump_to("parent")
      return
    end
  end
  render()
end

local function open_path(path)
  local cmd = M.opts.open
  if type(cmd) == "function" then
    cmd(path)
    return
  end
  local argv = {}
  for i, v in ipairs(cmd) do argv[i] = v end
  argv[#argv + 1] = path
  local ok, err = pcall(rex.exec.start, argv)
  if not ok then log("open failed: %s", tostring(err)) end
end

local function activate()
  if not alive() then return end
  local row = current()
  if not row then return end
  if row.dir then
    S.expanded[row.path] = not S.expanded[row.path]
    render()
    return
  end
  open_path(row.path)
end

local function cd_here()
  if not alive() then return end
  local row = current()
  if not row or not S.prev_block then return end
  local dir = row.dir and row.path or nil
  if not dir then return end
  rex.block.call(TERM, "write", {
    block_id = S.prev_block,
    data = "cd " .. rex.json.encode(dir) .. "\n",
  })
end

local function toggle_hidden()
  if not alive() then return end
  S.hidden = not S.hidden
  render()
end

-- Redraw the tree. When the terminal moved to another directory, the
-- tree follows it: the root becomes the new directory and the folders are
-- collapsed again, because the old expansion set belongs to the old tree.
local function refresh()
  if not alive() then return end
  if S.prev_block then
    local dir = cwd_of(S.prev_block)
    if dir and dir ~= S.root then
      S.root = dir
      S.expanded = { [dir] = true }
      S.cursor = 1
      S.scroll = 0
    end
  end
  render()
end

local function filter_char(ch)
  if not alive() then return end
  S.filter = S.filter .. ch
  S.cursor = 1
  S.scroll = 0
  render()
end

local function filter_backspace()
  if not alive() then return end
  S.filter = S.filter:sub(1, #S.filter - 1)
  S.cursor = 1
  render()
end

local function filter_clear()
  if not alive() then return end
  S.filter = ""
  S.cursor = 1
  render()
end

-- Actions ------------------------------------------------------------------
-- Every action the key mode uses lives here. Rex runs actions, not Lua
-- functions, inside a mode.

local function action(name, title, description, fn)
  rex.action{
    name = name,
    title = title,
    description = description,
    run = function(ctx, args)
      args = args or {}
      return fn(ctx, args)
    end,
  }
end

local function setup_actions()
  action("rex_tree_toggle", "Tree: Toggle",
         "Open or close the floating directory tree",
         function(ctx, args) return open_tree(ctx, args) end)

  action("rex_tree_open", "Tree: Open",
         "Open the floating directory tree",
         function(ctx, args)
           if S.block_id then close_tree() end
           return open_tree(ctx, args)
         end)

  action("rex_tree_close", "Tree: Close",
         "Close the floating directory tree",
         function() return close_tree() end)

  action("rex_tree_move", "Tree: Move",
         "Move the selection in the tree",
         function(_, args) move(tonumber(args.amount) or 0) end)

  action("rex_tree_goto", "Tree: Go To",
         "Jump in the tree (top, bottom, parent)",
         function(_, args) jump_to(args.where or "top") end)

  action("rex_tree_fold", "Tree: Fold",
         "Expand or collapse the selected folder",
         function(_, args) fold(args.direction or "in") end)

  action("rex_tree_activate", "Tree: Activate",
         "Open the selected file, or expand the selected folder",
         function() activate() end)

  action("rex_tree_open_selected", "Tree: Open Selected",
         "Open the selected file with the configured command",
         function()
           if not alive() then return end
           local row = current()
           if row then open_path(row.path) end
         end)

  action("rex_tree_cd", "Tree: Change Directory",
         "Change the previous pane's directory to the selected folder",
         function() cd_here() end)

  action("rex_tree_hidden", "Tree: Hidden Files",
         "Show or hide dotfiles",
         function() toggle_hidden() end)

  action("rex_tree_refresh", "Tree: Refresh",
         "Redraw the tree",
         function() refresh() end)

  action("rex_tree_filter", "Tree: Filter",
         "Type into the tree's filter",
         function(_, args) filter_char(args.ch or "") end)

  action("rex_tree_filter_backspace", "Tree: Filter Backspace",
         "Delete the last character of the filter",
         function() filter_backspace() end)

  action("rex_tree_filter_clear", "Tree: Filter Clear",
         "Clear the filter",
         function() filter_clear() end)
end

-- Key mode -----------------------------------------------------------------
-- The mode is exclusive: while it is active only its own keys do anything,
-- so nothing reaches the terminal under the tree.

local function setup_mode()
  rex.mode(MODE, { exclusive = true })

  local bind = function(key, name, args)
    rex.bind(MODE .. "/" .. key, name, args)
  end

  bind(M.opts.toggle_key, "rex_tree_toggle")
  bind("escape", "rex_tree_close")
  bind("ctrl+c", "rex_tree_close")

  bind("up", "rex_tree_move", { amount = -1 })
  bind("down", "rex_tree_move", { amount = 1 })
  bind("ctrl+k", "rex_tree_move", { amount = -1 })
  bind("ctrl+j", "rex_tree_move", { amount = 1 })
  bind("left", "rex_tree_goto", { where = "parent" })
  bind("right", "rex_tree_fold", { direction = "in" })
  bind("home", "rex_tree_goto", { where = "top" })
  bind("end", "rex_tree_goto", { where = "bottom" })
  bind("pageup", "rex_tree_move", { amount = -10 })
  bind("pagedown", "rex_tree_move", { amount = 10 })

  bind("enter", "rex_tree_activate")
  bind("space", "rex_tree_fold", { direction = "in" })
  bind("ctrl+o", "rex_tree_open_selected")
  bind("ctrl+d", "rex_tree_cd")
  bind("ctrl+h", "rex_tree_hidden")
  bind("ctrl+r", "rex_tree_refresh")
  bind("ctrl+u", "rex_tree_filter_clear")
  bind("backspace", "rex_tree_filter_backspace")

  -- Typing filters the tree.
  for c = string.byte("a"), string.byte("z") do
    bind(string.char(c), "rex_tree_filter", { ch = string.char(c) })
  end
  for c = string.byte("0"), string.byte("9") do
    bind(string.char(c), "rex_tree_filter", { ch = string.char(c) })
  end
end

-- Setup --------------------------------------------------------------------

function M.setup(opts)
  opts = opts or {}
  for k, v in pairs(opts) do
    M.opts[k] = v
  end

  rex.bind(M.opts.toggle_key, "rex_tree_toggle")
  setup_mode()
  setup_actions()
  return M
end

return M
